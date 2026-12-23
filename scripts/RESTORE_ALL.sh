#!/bin/bash
set -euo pipefail

# Stable collation: `sort -r` and `[ a \> b ]` must pick the newest backup by
# name regardless of the server's locale.
export LC_COLLATE=C

# Ensure HOME is set for temp directories
export HOME="${HOME:?ERROR: HOME environment variable not set}"

# `sudo bash RESTORE_ALL.sh` runs with HOME=/root (SUDO_USER=ubuntu) while the
# backup cron runs with HOME=/home/ubuntu. Resolve the invoking user's home so
# both take the SAME locks.
_lock_home() {
    local h=""
    if [[ -n "${SUDO_USER:-}" ]]; then
        h=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6) || true
    fi
    printf '%s' "${h:-${HOME:-/tmp}}"
}

# ==== Prevent concurrent executions ====
LOCK_DIR="$(_lock_home)/.locks"
mkdir -p "$LOCK_DIR" && chmod 700 "$LOCK_DIR"
LOCK_FILE="$LOCK_DIR/restore_all.lock"
exec 9>"$LOCK_FILE"
if ! flock -n -x 9; then
    echo "ERROR: Restore already in progress ($LOCK_FILE)"
    exit 1
fi

# ==== Block the hourly backup/upload cron for the restore duration ====
# smart_backup.sh (:00) and upload_backups_to_gdrive.sh (:05) take their own
# locks. Without these, a restore overlapping the hour could upload a
# half-imported DB / half-extracted webroot as the newest cloud backup.
exec 201>"$LOCK_DIR/smart_backup.lock"
exec 202>"$LOCK_DIR/upload_gdrive.lock"
if ! flock -w 600 201; then
    echo "ERROR: smart_backup is running (waited 10 min) — retry after it finishes"
    exit 1
fi
if ! flock -w 600 202; then
    echo "ERROR: cloud upload is running (waited 10 min) — retry after it finishes"
    exit 1
fi

# ==== Load shared functions ====
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common_functions.sh
source "$SCRIPT_DIR/common_functions.sh"
load_env "$SCRIPT_DIR/.env"
# Cloud archives (project ~470MB, tiles ~380MB) can exceed the 600s
# rclone_retry cap on a slow Drive day — the timeout would kill a healthy
# copy mid-flight. Match the upload script's 1800s.
export RCLONE_CMD_TIMEOUT="${RCLONE_CMD_TIMEOUT:-1800}"
MODX_TABLE_PREFIX="${MODX_TABLE_PREFIX:-modx_}"
MODX_TABLE_PREFIX="${MODX_TABLE_PREFIX,,}"

if ! [[ "$MODX_TABLE_PREFIX" =~ ^[a-z0-9_]+$ ]]; then
    echo "ERROR: MODX_TABLE_PREFIX contains invalid characters or uppercase letters: '$MODX_TABLE_PREFIX'"
    exit 1
fi

# ==== Validate required env vars ====
: "${DB_NAME:?ERROR: DB_NAME not set in .env or environment}"
if ! [[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
    echo "ERROR: DB_NAME contains invalid characters: '$DB_NAME'"
    exit 1
fi
: "${DOMAIN:?ERROR: DOMAIN not set in .env or environment}"

# Parse mode (must come before log block so $MODE is available)
MODE="${1:-interactive}" # interactive or --auto-latest

# Setup restore log
RESTORE_LOG="/home/ubuntu/backups/restore_$(date +%Y%m%d_%H%M%S).log"
mkdir -p "$(dirname "$RESTORE_LOG")"
{
    echo "=== RESTORE STARTED ==="
    echo "Time: $(date)"
    echo "Mode: $MODE"
    echo "User: ${USER:-$(id -un 2>/dev/null || echo unknown)}"
    echo "Host: $(hostname)"
} >>"$RESTORE_LOG"

# ==== Settings ====
: "${RCLONE_REMOTE:=gdrive-crypt}"
: "${REMOTE_BASE:=DreamSeed/backups}"

if systemctl is-active --quiet nginx 2>/dev/null; then
    WEB_SERVICE="nginx"
else
    WEB_SERVICE="apache2"
fi

PHP_FPM=$(systemctl list-units --type=service --state=running 2>/dev/null |
    grep -oPm1 'php[\d.]+-fpm' || true)
PHP_FPM="${PHP_FPM:-php-fpm}"

if [ "$WEB_SERVICE" = "nginx" ]; then
    SITE_DOMAIN=$(grep -hs "server_name" /etc/nginx/sites-available/*.conf 2>/dev/null |
        grep -v "server_name _" | awk '{print $2}' | tr -d ';' | head -1 || true)
else
    SITE_DOMAIN=$(grep -rh "ServerName" /etc/apache2/sites-enabled/ 2>/dev/null |
        awk '{print $2}' | head -1 || true)
fi
SITE_URL="https://${SITE_DOMAIN:-localhost}"

PROJECT_DIR="${PROJECT_DIR:-/var/www/html}"
PROJECT_DIR="$(realpath "$PROJECT_DIR" 2>/dev/null || echo "$PROJECT_DIR")"
BACKUP_DIR="${BACKUP_DIR:-/home/ubuntu/backups}"

ENV=$(detect_env)
ENV_DISPLAY=$(format_env_display "$ENV")

START_TIME=$(date +%s)

SERVICES_STOPPED=0
RESTORE_TEMP_DIRS=()
CLEANED=0
PROJECT_MOVED=0
# select_backup_cloud runs in a command substitution: its temp dirs cannot
# reach RESTORE_TEMP_DIRS, so record them in a file the EXIT trap reads.
RESTORE_TEMP_INDEX=$(mktemp "${TMPDIR:-/tmp}/restore_dirs.XXXXXX") && chmod 600 "$RESTORE_TEMP_INDEX"

cleanup_trap() {
    # Idempotent: a second signal during cleanup must not re-run it.
    [ "$CLEANED" -eq 1 ] && return 0
    CLEANED=1
    # Do NOT unlink the lock file: flock locks the inode, and deleting it here
    # (before the fd closes) lets a concurrent restore create a fresh inode and
    # acquire the lock while we're still running (TOCTOU). The lock is released
    # by exec 9>&-; the leftover file is harmless — same pattern as
    # check_services.sh / smart_backup.sh.
    exec 9>&-
    for _d in "${RESTORE_TEMP_DIRS[@]:-}"; do
        rm -rf "$_d" 2>/dev/null || true
    done
    if [ -f "${RESTORE_TEMP_INDEX:-}" ]; then
        while IFS= read -r _d; do
            [ -n "$_d" ] && rm -rf "$_d" 2>/dev/null || true
        done <"$RESTORE_TEMP_INDEX"
        rm -f "$RESTORE_TEMP_INDEX"
    fi
    # Interrupted mid-project-restore: the live webroot is the partial extract,
    # the previous one is in .bak.$$. Put the previous one back.
    if [ "${PROJECT_MOVED:-0}" -eq 1 ] && [ -d "${PROJECT_DIR}.bak.$$" ]; then
        echo "Interrupted: restoring the previous webroot from ${PROJECT_DIR}.bak.$$" >&2
        sudo rm -rf "$PROJECT_DIR" 2>/dev/null || true
        if sudo mv "${PROJECT_DIR}.bak.$$" "$PROJECT_DIR" 2>/dev/null; then
            PROJECT_MOVED=0
            declare -F mount_cache_tmpfs >/dev/null && mount_cache_tmpfs 2>/dev/null || true
        else
            echo "MANUAL RECOVERY: sudo mv '${PROJECT_DIR}.bak.$$' '$PROJECT_DIR'" >&2
        fi
    fi
    # PRE_RESTORE_BACKUP_DIR is handled separately (not via RESTORE_TEMP_DIRS):
    # it holds the only recovery snapshot, so it must survive any exit path
    # (error, interrupt, or "manual intervention required") except a fully
    # clean run — SNAPSHOT_SAFE_TO_DELETE is only set to 1 right before a
    # successful exit.
    if [ -n "${PRE_RESTORE_BACKUP_DIR:-}" ] && [ -d "$PRE_RESTORE_BACKUP_DIR" ]; then
        if [ "${SNAPSHOT_SAFE_TO_DELETE:-0}" -eq 1 ]; then
            rm -rf "$PRE_RESTORE_BACKUP_DIR" 2>/dev/null || true
        else
            echo "Preserving pre-restore snapshot for manual recovery: $PRE_RESTORE_BACKUP_DIR" >&2
        fi
    fi
    if [ "$SERVICES_STOPPED" -eq 1 ]; then
        if [ "$MODE" = "interactive" ]; then
            echo ""
            echo -e "${RED}Interrupted! Restarting services...${NC}"
        else
            echo "Restarting services..."
        fi
        sudo systemctl start "$PHP_FPM" "$WEB_SERVICE" 2>/dev/null || true
    fi
}
trap cleanup_trap EXIT
# INT/TERM must exit; the EXIT trap runs cleanup once (130/143 = 128+signal).
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# ==== Message helpers (moved to restore_helpers.sh) ====
# Sourced here, at the same point in the flow as the original definitions,
# with common_functions.sh's colour variables already in scope.
# shellcheck source=restore_helpers.sh
source "$SCRIPT_DIR/restore_helpers.sh"

select_backup() {
    local dir="$1"
    local pattern="$2"

    local files=()
    while IFS= read -r f; do files+=("$f"); done < <(find "$dir" -maxdepth 1 -name "$pattern" -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)

    if [ ${#files[@]} -eq 0 ]; then
        echo -e "${RED}No backups found in $dir${NC}" >&2
        return 1
    fi

    echo -e "${YELLOW}Available backups:${NC}" >&2
    echo "" >&2
    for i in "${!files[@]}"; do
        SIZE=$(du -h "${files[$i]}" | cut -f1)
        echo -e "  ${GREEN}$((i + 1))${NC}. $(basename "${files[$i]}")  ${CYAN}[$SIZE]${NC}" >&2
    done
    echo "" >&2

    local choice
    read -r -p "Select number (Enter = skip): " choice >&2
    echo "" >&2

    if [ -z "$choice" ]; then
        echo -e "${YELLOW}Skipped.${NC}" >&2
        return 0
    fi

    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#files[@]}" ]; then
        local selected="${files[$((choice - 1))]}"
        echo -e "${GREEN}Selected:${NC} $(basename "$selected")" >&2
        echo "$selected"
        return 0
    else
        echo -e "${RED}Invalid selection!${NC}" >&2
        return 1
    fi
}

select_backup_cloud() {
    local remote_path="$1"
    local pattern="$2"

    local files=()
    while IFS= read -r f; do files+=("$f"); done < <(rclone_retry lsf "$RCLONE_REMOTE:$REMOTE_BASE/$remote_path/" --files-only --format tps 2>/dev/null | grep "$pattern" | sort -t';' -k1 -r || true)

    if [ ${#files[@]} -eq 0 ]; then
        echo -e "${RED}No backups found on GDrive ($remote_path)${NC}" >&2
        return 1
    fi

    echo -e "${YELLOW}Available backups (GDrive):${NC}" >&2
    echo "" >&2
    for i in "${!files[@]}"; do
        local line="${files[$i]}"
        local name="${line#*;}"
        name="${name%;*}"
        local size="${line##*;}"
        local size_str=""
        if [ "$size" -gt 1048576 ]; then
            size_str="$((size / 1048576))MB"
        else
            size_str="$((size / 1024))KB"
        fi
        echo -e "  ${GREEN}$((i + 1))${NC}. $(basename "$name")  ${CYAN}[$size_str]${NC}" >&2
    done
    echo "" >&2

    local choice
    read -r -p "Select number (Enter = skip): " choice >&2
    echo "" >&2

    if [ -z "$choice" ]; then
        echo -e "${YELLOW}Skipped.${NC}" >&2
        return 0
    fi

    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#files[@]}" ]; then
        local line="${files[$((choice - 1))]}"
        local selected_name="${line#*;}"
        selected_name="${selected_name%;*}"
        echo -e "${GREEN}Selected:${NC} $(basename "$selected_name")" >&2
        echo -e "${YELLOW}Downloading...${NC}" >&2
        local temp_dir
        temp_dir=$(mktemp -d "${HOME:?}/.tmp_restore_XXXXXX")
        # Runs inside $(...): an array append would be lost (see the index file).
        printf '%s\n' "$temp_dir" >>"${RESTORE_TEMP_INDEX:?RESTORE_TEMP_INDEX not set}"
        # >&2 keeps rclone chatter off stdout — this function's stdout IS the
        # return value when called via command substitution. rclone_retry adds
        # linear-backoff retries like every other rclone call in this repo.
        rclone_retry copy "$RCLONE_REMOTE:$REMOTE_BASE/$remote_path/$(basename "$selected_name")" "$temp_dir/" >&2
        local temp_file
        temp_file="$temp_dir/$(basename "$selected_name")"
        if [ -f "$temp_file" ]; then
            echo -e "${GREEN}✓ Downloaded to $temp_file${NC}" >&2
            echo "$temp_file"
            return 0
        else
            echo -e "${RED}✗ Download failed!${NC}" >&2
            return 1
        fi
    else
        echo -e "${RED}Invalid selection!${NC}" >&2
        return 1
    fi
}

# ==== INTERACTIVE MODE ====
if [ "$MODE" != "--auto-latest" ]; then
    # ====== Header ======
    print_header "Restore DreamSeed"

    # ================================================
    # STEP 0: Choose source (local or cloud)
    # ================================================
    echo -e "${YELLOW}Source:${NC}"
    echo ""
    echo -e "  ${GREEN}1${NC}) Local backups"
    echo -e "  ${GREEN}2${NC}) GDrive (cloud)"
    echo ""
    read -r -p "Your choice: " SOURCE_CHOICE
    echo ""
    case "$SOURCE_CHOICE" in
        1) SOURCE="local" ;;
        2) SOURCE="cloud" ;;
        *)
            echo -e "${YELLOW}Default: local${NC}"
            SOURCE="local"
            echo ""
            ;;
    esac

    # DESIGN: ENV_SUFFIX is intentionally empty — interactive restore always
    # browses prod cloud paths (DreamSeed/backups/project/ and db/).
    # Dev environments have no independent backup pipeline; they are ephemeral
    # copies of prod. Dev cloud uploads go to *-dev/ paths but are never
    # consumed by any restore flow. See detect_env() in common_functions.sh.
    ENV_SUFFIX=""

    # ================================================
    # STEP 1: What to restore?
    # ================================================
    show_menu
    read -r -p "Your choice: " MENU_CHOICE
    echo ""

    SELECTED_PROJECT=""
    SELECTED_DB=""
    SELECTED_REDIS=""
    SELECTED_TILES=""

    case "$MENU_CHOICE" in
        1)
            RESTORE_PROJECT=1
            RESTORE_DB=0
            ;;
        2)
            RESTORE_PROJECT=0
            RESTORE_DB=1
            ;;
        3)
            RESTORE_PROJECT=1
            RESTORE_DB=1
            ;;
        4)
            echo -e "${YELLOW}Exit.${NC}"
            exit 0
            ;;
        *)
            echo -e "${RED}Invalid choice!${NC}"
            exit 1
            ;;
    esac

    # ================================================
    # STEP 2: Select backup files
    # ================================================
    if [ "$RESTORE_PROJECT" -eq 1 ]; then
        if [ "$SOURCE" = "cloud" ]; then
            SELECTED_PROJECT=$(select_backup_cloud "project${ENV_SUFFIX}" "DreamSeed_") || exit 1
        else
            SELECTED_PROJECT=$(select_backup "$BACKUP_DIR/project" "*.tar.gz") || exit 1
        fi
    fi

    if [ "$RESTORE_DB" -eq 1 ]; then
        if [ "$SOURCE" = "cloud" ]; then
            SELECTED_DB=$(select_backup_cloud "db${ENV_SUFFIX}" "db_") || exit 1
        else
            SELECTED_DB=$(select_backup "$BACKUP_DIR/db" "*.sql.gz") || exit 1
        fi
    fi

    # Try to select Redis backup if "all" was chosen (optional — doesn't fail if not found)
    if [[ "$RESTORE_PROJECT" -eq 1 && "$RESTORE_DB" -eq 1 ]]; then
        if [ "$SOURCE" = "cloud" ]; then
            SELECTED_REDIS=$(select_backup_cloud "redis${ENV_SUFFIX}" "redis_dump_") || SELECTED_REDIS=""
        else
            SELECTED_REDIS=$(select_backup "$BACKUP_DIR/redis" "*.rdb") || SELECTED_REDIS=""
        fi
    fi

    # Tiles restore alongside the project (optional).
    if [ "$RESTORE_PROJECT" -eq 1 ]; then
        if [ "$SOURCE" = "cloud" ]; then
            SELECTED_TILES=$(select_backup_cloud "tiles${ENV_SUFFIX}" "DreamSeed_tiles_") || SELECTED_TILES=""
        else
            SELECTED_TILES=$(select_backup "$BACKUP_DIR/tiles" "DreamSeed_tiles_*.tar.gz") || SELECTED_TILES=""
        fi
    fi

    echo ""

    # Nothing to restore
    if [ -z "$SELECTED_PROJECT" ] && [ -z "$SELECTED_DB" ]; then
        echo -e "${RED}Nothing selected. Exiting.${NC}"
        exit 0
    fi

    # ================================================
    # STEP 3: Confirmation
    # ================================================
    echo ""
    echo -e "${RED}⚠️  WARNING! The following will be performed:${NC}"
    [ -n "$SELECTED_PROJECT" ] && echo -e "  - Replace project files: ${CYAN}$(basename "$SELECTED_PROJECT")${NC}"
    [ -n "$SELECTED_DB" ] && echo -e "  - Overwrite database: ${CYAN}$(basename "$SELECTED_DB")${NC}"
    [ -n "$SELECTED_REDIS" ] && echo -e "  - Restore Redis sessions: ${CYAN}$(basename "$SELECTED_REDIS")${NC}"
    [ -n "$SELECTED_TILES" ] && echo -e "  - Restore map tiles: ${CYAN}$(basename "$SELECTED_TILES")${NC}"
    echo -e "  - Stop $WEB_SERVICE and PHP-FPM"
    echo -e "  - Clear MODX cache"
    echo ""
    read -r -p "Continue? (yes/no): " CONFIRM

    if [ "$CONFIRM" != "yes" ]; then
        echo -e "${RED}Aborted.${NC}"
        exit 0
    fi

    echo ""

# ==== AUTO MODE (--auto-latest) ====
else
    RESTORE_PROJECT=1
    RESTORE_DB=1

    # Local-first: local backups are authoritative when fresh (DB dumps run
    # hourly and uploads are separately alerted, so cloud cannot be newer).
    # Cloud is consulted only when the local DB backup is missing or stale
    # (>= 6h): one metadata-only rclone lsf, then only the newest file per
    # type is downloaded. PROD paths always (dev/test restore prod data).
    SELECTED_PROJECT=$(list_backups "$BACKUP_DIR/project" 'DreamSeed_*.tar.gz' | head -1) || true
    SELECTED_DB=$(list_backups "$BACKUP_DIR/db" 'db_*.sql.gz' | head -1) || true
    SELECTED_REDIS=$(list_backups "$BACKUP_DIR/redis" 'redis_dump_*.rdb' | head -1) || true
    SELECTED_TILES=$(list_backups "$BACKUP_DIR/tiles" 'DreamSeed_tiles_*.tar.gz' | head -1) || true

    # RESTORE_PROJECT_PIN=<DreamSeed_YYYY-MM-DD_HH-MM.tar.gz> restores THAT cloud
    # archive instead of the newest one. The weekly DR drill needs it: the deploy
    # extracts prod's archive at T1, then the cloud leg runs ~20 min later at T2
    # when prod's hourly backup may already hold a different tree — comparing the
    # two would fail on a perfectly healthy restore. Also usable for a targeted
    # rollback to a known point in time.
    PROJECT_PIN="${RESTORE_PROJECT_PIN:-}"
    if [ -n "$PROJECT_PIN" ]; then
        case "$PROJECT_PIN" in
            DreamSeed_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9][0-9]-[0-9][0-9].tar.gz) ;;
            *)
                echo "ERROR: RESTORE_PROJECT_PIN is not a project backup name: '$PROJECT_PIN'"
                exit 1
                ;;
        esac
        echo "Project archive pinned: $PROJECT_PIN"
        # Local copies are ignored for the project — the pinned file must come
        # from the cloud, otherwise this isn't the cloud restore path at all.
        SELECTED_PROJECT=""
    fi

    _db_age=0
    if [ -n "$SELECTED_DB" ]; then
        if _db_mtime=$(stat -c %Y "$SELECTED_DB" 2>/dev/null); then
            _db_age=$(($(date +%s) - _db_mtime))
        else
            # Vanished between listing and stat: without this guard set -e would
            # abort the arithmetic silently. Drop it so cloud selection runs.
            echo -e "${YELLOW}  ⚠ Selected DB backup unreadable (vanished?): $SELECTED_DB${NC}" >&2
            SELECTED_DB=""
        fi
    fi

    _cloud_listing=""
    if [ -z "$SELECTED_DB" ] || [ "$_db_age" -ge 21600 ] || [ -z "$SELECTED_PROJECT" ]; then
        echo "Local backups missing or DB $((_db_age / 3600))h old — checking cloud..."
        _cloud_listing=$(rclone_retry lsf "$RCLONE_REMOTE:$REMOTE_BASE/" --files-only --recursive --fast-list 2>/dev/null) || {
            echo -e "${YELLOW}  ⚠ Cloud listing failed — using local backups only${NC}" >&2
            _cloud_listing=""
        }
    fi

    # NOTE: cloud selection sorts file NAMES lexicographically (sort -r), not by
    # mtime — unlike the interactive selector (rclone lsf --format tps). This is
    # only correct because backups embed ISO timestamps (db_2026-08-15_14-31...)
    # whose lexicographic order == chronological. If the naming format ever
    # changes (smart_backup.sh DATE), the newest cloud backup will silently be
    # wrong. Rewrite to mtime-based sorting when that happens.
    _fetch() {
        local dir="$1" subdir="$2" cur="$3" pin="${4:-}" cloud_new=""
        if [ -n "$pin" ]; then
            cloud_new="$pin"
        elif [ -n "$_cloud_listing" ]; then
            cloud_new=$(printf '%s\n' "$_cloud_listing" |
                grep -E "^${subdir}/" | sed "s#^${subdir}/##" | sort -r | head -1) || true
        fi
        if [ -n "$cloud_new" ] && { [ -z "$cur" ] || [ "$cloud_new" \> "$(basename "$cur")" ]; }; then
            echo "  ${subdir}: downloading cloud backup ${cloud_new}${pin:+ (pinned)}" >&2
            mkdir -p "$dir"
            if rclone_retry copy "$RCLONE_REMOTE:$REMOTE_BASE/${subdir}/${cloud_new}" "$dir/" >/dev/null 2>&1; then
                echo "$dir/$cloud_new"
                return 0
            fi
            echo -e "${YELLOW}  ⚠ ${subdir}: cloud download failed — keeping local${NC}" >&2
        fi
        printf '%s' "$cur"
    }

    SELECTED_PROJECT=$(_fetch "$BACKUP_DIR/project" "project" "$SELECTED_PROJECT" "$PROJECT_PIN")
    SELECTED_DB=$(_fetch "$BACKUP_DIR/db" "db" "$SELECTED_DB")
    SELECTED_REDIS=$(_fetch "$BACKUP_DIR/redis" "redis" "$SELECTED_REDIS")

    # Tiles are content-addressed — _fetch's name sort can't rank them; use mtime.
    if [ -z "$SELECTED_TILES" ]; then
        _ctiles=$(rclone_retry lsf "$RCLONE_REMOTE:$REMOTE_BASE/tiles/" --files-only --format tp 2>/dev/null | sort | tail -1 | cut -d';' -f2 || true)
        if [ -n "$_ctiles" ]; then
            echo "  tiles: downloading newest cloud backup $_ctiles" >&2
            mkdir -p "$BACKUP_DIR/tiles"
            if rclone_retry copy "$RCLONE_REMOTE:$REMOTE_BASE/tiles/$_ctiles" "$BACKUP_DIR/tiles/" >/dev/null 2>&1; then
                SELECTED_TILES="$BACKUP_DIR/tiles/$_ctiles"
            else
                echo -e "${YELLOW}  ⚠ tiles: cloud download failed${NC}" >&2
            fi
        fi
    fi

    if [ -z "$SELECTED_PROJECT" ] || [ -z "$SELECTED_DB" ]; then
        echo "ERROR: Latest backups not found (local or GDrive)"
        echo "Project: $SELECTED_PROJECT"
        echo "DB: $SELECTED_DB"
        exit 1
    fi

    echo "Restoring from latest backups..."
    echo "Project: $(basename "$SELECTED_PROJECT")"
    echo "DB: $(basename "$SELECTED_DB")"
    [ -n "$SELECTED_REDIS" ] && echo "Redis: $(basename "$SELECTED_REDIS")"
    if _db_mtime=$(stat -c %Y "$SELECTED_DB" 2>/dev/null); then
        _db_age=$(($(date +%s) - _db_mtime))
    else
        echo -e "${RED}✗ Cannot read DB backup timestamp: $SELECTED_DB${NC}" >&2
        exit 1
    fi
    if [ "$_db_age" -ge 21600 ]; then
        echo -e "${RED}  ⚠ WARNING: newest DB backup is $((_db_age / 3600))h old — backups may have stalled${NC}" >&2
    fi
    echo ""
fi

# ==== STEP 4: Validate archives ====

if [ "$MODE" = "interactive" ]; then
    echo -e "${YELLOW}[0] Validating archive integrity...${NC}"
else
    echo "Validating archive integrity..."
fi

if [ -n "$SELECTED_PROJECT" ]; then
    if ! timeout 300 sudo tar -tzf "$SELECTED_PROJECT" >/dev/null 2>&1; then
        echo -e "${RED}✗ Project archive corrupted: $(basename "$SELECTED_PROJECT")${NC}"
        exit 1
    fi
    # Hardlink members bypass the name check below (tar stores the target in
    # the header, not the member name), so the Python check resolves them too.
    if timeout 300 sudo tar -tzf "$SELECTED_PROJECT" 2>/dev/null | pipe_has -E '^/|(^|/)\.\.(/|$)'; then
        echo -e "${RED}✗ Project archive contains absolute or path-traversal entries: $(basename "$SELECTED_PROJECT")${NC}"
        exit 1
    fi
    # Reject:
    #  - member types other than regular file/dir/symlink/hardlink (devices,
    #    FIFOs, …): extracting those as root into the webroot is never wanted;
    #  - links whose target ESCAPES the project dir (absolute path, or a
    #    relative target whose .. resolves above the top-level dir). Extracting
    #    one as root would let later archive entries write through it (tar-slip).
    # Symlink targets are relative to the member's dir, hardlink targets to the
    # archive root. Relative in-tree links (vendor/bin/carbon -> ../nesbot/carbon)
    # are fine.
    if ! timeout 300 sudo python3 - "$SELECTED_PROJECT" "$(basename "$PROJECT_DIR")" <<'PYEOF' 2>/dev/null
import tarfile, sys, posixpath

archive, top = sys.argv[1], sys.argv[2]
with tarfile.open(archive, "r:gz") as tf:
    for m in tf.getmembers():
        if not (m.isreg() or m.isdir() or m.issym() or m.islnk()):
            print(f"unsafe: {m.name} is not a regular file/dir/link (type {m.type!r})"); sys.exit(1)
        if not (m.issym() or m.islnk()):
            continue
        t = m.linkname
        if t.startswith("/"):
            print(f"unsafe: {m.name} -> {t} (absolute)"); sys.exit(1)
        base = posixpath.dirname(m.name) if m.issym() else ""
        resolved = posixpath.normpath(posixpath.join(base, t))
        if resolved != top and not resolved.startswith(top + "/"):
            print(f"unsafe: {m.name} -> {t} (escapes to {resolved})"); sys.exit(1)
PYEOF
    then
        echo -e "${RED}✗ Project archive contains unsafe links or special member types: $(basename "$SELECTED_PROJECT")${NC}"
        exit 1
    fi
    # Pre-extraction layout check: the archive's top-level dir must match the
    # project dir name (smart_backup archives as "-C dirname basename"). Catches
    # a wrong/renamed archive BEFORE extraction, not via post-hoc rollback.
    _proj_listing=$(timeout 300 sudo tar -tzf "$SELECTED_PROJECT" 2>/dev/null || true)
    _topdir=$(printf '%s\n' "$_proj_listing" | head -1 | cut -d/ -f1 || true)
    if [[ -z "$_topdir" || "$_topdir" != "$(basename "$PROJECT_DIR")" ]]; then
        echo -e "${RED}✗ Project archive top-level '${_topdir:-<empty>}' != expected '$(basename "$PROJECT_DIR")': $(basename "$SELECTED_PROJECT")${NC}"
        exit 1
    fi
    # New-format archives keep an empty tiles/ marker (contents live in the tiles
    # artifact) — without that artifact the restore would silently lose the map.
    if grep -qE '^[^/]+/tiles/$' <<<"$_proj_listing" \
        && ! grep -qE '^[^/]+/tiles/.' <<<"$_proj_listing" \
        && [ -z "$SELECTED_TILES" ]; then
        echo -e "${RED}✗ Project archive expects tiles (empty tiles/ marker) but no tiles backup — restore would lose the map${NC}"
        exit 1
    fi
    echo -e "${GREEN}✓ Project archive: OK${NC}"
fi
if [ -n "$SELECTED_DB" ]; then
    if ! timeout 300 gunzip -t "$SELECTED_DB" 2>/dev/null; then
        echo -e "${RED}✗ DB archive corrupted: $(basename "$SELECTED_DB")${NC}"
        exit 1
    fi
    echo -e "${GREEN}✓ DB archive: OK${NC}"
fi
echo ""

# ==== STEP 5: Stop services ====

if [ "$MODE" = "interactive" ]; then
    echo -e "${YELLOW}[1] Stopping services...${NC}"
else
    echo "Stopping services..."
fi

# Set before the stops: if nginx stopped but php-fpm failed, the EXIT trap must
# still restart what was stopped.
SERVICES_STOPPED=1
if ! sudo systemctl stop "$PHP_FPM" "$WEB_SERVICE" 2>/dev/null; then
    echo -e "${RED}✗ Failed to stop services!${NC}"
    exit 1
fi
echo -e "${GREEN}✓ Services stopped${NC}"
echo ""

# ==== STEP 5.5: Backup current state (emergency snapshot) ====

if [ "$MODE" = "interactive" ]; then
    echo -e "${YELLOW}[1.5] Backing up current state...${NC}"
else
    echo "Backing up current state..."
fi

PRE_RESTORE_BACKUP_DIR=$(mktemp -d "${HOME:?}/.tmp_pre_restore_XXXXXX")
SNAPSHOT_SAFE_TO_DELETE=0
DB_SNAPSHOT_OK=0
DB_SNAPSHOT_LOG="$PRE_RESTORE_BACKUP_DIR/db_snapshot_error.log"
DB_IMPORT_LOG="$PRE_RESTORE_BACKUP_DIR/db_import_error.log"

if [ -n "$SELECTED_DB" ]; then
    BACKUP_DB_FILE="$PRE_RESTORE_BACKUP_DIR/db_snapshot.sql.gz"
    if mysqldump --single-transaction --routines --events --triggers "$DB_NAME" 2>"$DB_SNAPSHOT_LOG" | gzip >"$BACKUP_DB_FILE"; then
        DB_SNAPSHOT_OK=1
        echo -e "${GREEN}✓ Database snapshot: $(du -h "$BACKUP_DB_FILE" | cut -f1)${NC}"
    else
        rm -f "$BACKUP_DB_FILE"
        echo -e "${YELLOW}⚠️  Database snapshot failed (continuing)${NC}"
        [ -s "$DB_SNAPSHOT_LOG" ] && {
            echo -e "${YELLOW}— dump error (tail):${NC}"
            tail -n 10 "$DB_SNAPSHOT_LOG"
        }
    fi
fi

if [ -n "$SELECTED_PROJECT" ]; then
    BACKUP_PROJ_FILE="$PRE_RESTORE_BACKUP_DIR/project_snapshot.tar.gz"
    if sudo tar -czf "$BACKUP_PROJ_FILE" -C /var/www . 2>/dev/null; then
        echo -e "${GREEN}✓ Project snapshot: $(du -h "$BACKUP_PROJ_FILE" | cut -f1)${NC}"
    else
        echo -e "${YELLOW}⚠️  Project snapshot failed (continuing)${NC}"
    fi
fi

echo -e "${CYAN}Emergency snapshot saved to: $PRE_RESTORE_BACKUP_DIR${NC}"
echo ""

# ==== STEP 6: Restore project ====

PROJECT_STATUS="⏭️ Skipped"

# MODX cache is a tmpfs mount; unmount before mv/rm, remount after (else the
# mount rides into .bak and rm -rf fails on the busy mountpoint).
umount_cache_tmpfs() { mountpoint -q "$1/core/cache" 2>/dev/null && sudo umount "$1/core/cache" 2>/dev/null || true; }
mount_cache_tmpfs() {
    mountpoint -q "$PROJECT_DIR/core/cache" 2>/dev/null && return 0
    # The project archive excludes core/cache entirely, so the dir must exist first.
    sudo mkdir -p "$PROJECT_DIR/core/cache" 2>/dev/null || true
    if ! sudo mount "$PROJECT_DIR/core/cache" 2>/dev/null; then
        # Never fall back to `mount -a`: that mounts EVERY fstab entry, not just
        # the MODX cache tmpfs. Read only the cache entry and mount exactly it.
        local _src="" _mp="" _fstype="" _opts="" _entry
        _entry=$(awk -v d="$PROJECT_DIR/core/cache" \
            '$1 !~ /^#/ && ($2 == d || $2 == d "/") {print $1, $2, $3, $4; exit}' /etc/fstab 2>/dev/null || true)
        if [ -n "$_entry" ]; then
            read -r _src _mp _fstype _opts <<<"$_entry"
            sudo mount -t "$_fstype" -o "${_opts:-defaults}" "$_src" "$_mp" 2>/dev/null || true
        fi
    fi
    mountpoint -q "$PROJECT_DIR/core/cache" 2>/dev/null || echo "WARNING: tmpfs not mounted at $PROJECT_DIR/core/cache (check fstab)" >&2
}

if [ -n "$SELECTED_PROJECT" ]; then
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[2] Restoring project...${NC}"
    else
        echo "Restoring project..."
    fi

    [[ "$PROJECT_DIR" == "/var/www" || "$PROJECT_DIR" == "/var/www/" ]] && {
        echo "ERROR: PROJECT_DIR cannot be /var/www"
        exit 1
    }
    [[ "$PROJECT_DIR" =~ ^/var/www/.+$ ]] || {
        echo "ERROR: PROJECT_DIR must be under /var/www/, got: $PROJECT_DIR"
        exit 1
    }

    # Backup current project (unmount cache tmpfs first — see helper above)
    if [ -d "$PROJECT_DIR" ]; then
        umount_cache_tmpfs "$PROJECT_DIR"
        # A stale .bak.<recycled pid> would make mv nest the webroot inside it.
        [ -e "${PROJECT_DIR}.bak.$$" ] && {
            echo "ERROR: stale snapshot ${PROJECT_DIR}.bak.$$ exists — remove it first" >&2
            exit 1
        }
        sudo mv "$PROJECT_DIR" "${PROJECT_DIR}.bak.$$"
        PROJECT_MOVED=1
    fi
    sudo mkdir -p "$PROJECT_DIR"

    # Stream from source (local file or cloud cache), no tmpfs.
    # --no-same-owner/--no-same-permissions: don't trust the archive's
    # ownership/modes (we re-own to www-data below) — blocks a hostile archive
    # from planting root-owned or setuid files on restore-as-root.
    if timeout 1800 gunzip -c "$SELECTED_PROJECT" | sudo tar --no-same-owner --no-same-permissions -xf - -C "$(dirname "$PROJECT_DIR")" 2>/dev/null; then
        # Verify structure
        if [ ! -f "$PROJECT_DIR/index.php" ]; then
            echo -e "${RED}✗ Restored project missing index.php — archive may be invalid${NC}"
            umount_cache_tmpfs "$PROJECT_DIR"
            sudo rm -rf "$PROJECT_DIR"
            [ -d "${PROJECT_DIR}.bak.$$" ] && sudo mv "${PROJECT_DIR}.bak.$$" "$PROJECT_DIR" || true
            mount_cache_tmpfs
            PROJECT_STATUS="❌ Archive structure error"
            RESTORE_RESULT=1
            echo -e "${RED}✗ Project restore failed!${NC}"
        else
            umount_cache_tmpfs "${PROJECT_DIR}.bak.$$"
            sudo rm -rf "${PROJECT_DIR}.bak.$$" 2>/dev/null || true
            PROJECT_MOVED=0
            sudo mkdir -p "$PROJECT_DIR/core/xpdo/cache"
            sudo chown -R www-data:www-data "$PROJECT_DIR"
            sudo chmod g+s "$PROJECT_DIR"
            mount_cache_tmpfs
            PROJECT_STATUS="✅ $(basename "$SELECTED_PROJECT")"
            echo -e "${GREEN}✓ Project restored${NC}"
        fi
    else
        # Rollback on failure
        umount_cache_tmpfs "$PROJECT_DIR"
        sudo rm -rf "$PROJECT_DIR"
        [ -d "${PROJECT_DIR}.bak.$$" ] && sudo mv "${PROJECT_DIR}.bak.$$" "$PROJECT_DIR" || true
        mount_cache_tmpfs
        PROJECT_STATUS="❌ Error"
        RESTORE_RESULT=1
        echo -e "${RED}✗ Project restore failed!${NC}"
    fi
else
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[2] Skipping project restore.${NC}"
    fi
fi
echo ""

# ==== STEP 6.5: Restore map tiles ====
# Tiles are excluded from the project archive — restore separately.

TILES_STATUS="⏭️ Skipped"

if [ -n "$SELECTED_TILES" ]; then
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[2.5] Restoring map tiles...${NC}"
    else
        echo "Restoring map tiles..."
    fi

    _tiles_ok=0
    if timeout 300 sudo tar -tzf "$SELECTED_TILES" >/dev/null 2>&1; then
        _tiles_listing=$(timeout 300 sudo tar -tzf "$SELECTED_TILES" 2>/dev/null || true)
        _tiles_top=$(printf '%s\n' "$_tiles_listing" | head -1 | cut -d/ -f1 || true)
        _tiles_safe=0
        if [ "$_tiles_top" = "tiles" ] && ! grep -qE '^/|(^|/)\.\.(/|$)' <<<"$_tiles_listing"; then
            # Same tar-slip guard as the project archive above: reject symlinks
            # whose target escapes the archive root (extracted as root).
            if timeout 300 sudo python3 - "$SELECTED_TILES" <<'PYEOF' 2>/dev/null
import tarfile, sys, posixpath

archive, top = sys.argv[1], "tiles"
with tarfile.open(archive, "r:gz") as tf:
    for m in tf.getmembers():
        if not m.issym():
            continue
        t = m.linkname
        if t.startswith("/"):
            print(f"unsafe: {m.name} -> {t} (absolute)"); sys.exit(1)
        resolved = posixpath.normpath(posixpath.join(posixpath.dirname(m.name), t))
        if resolved != top and not resolved.startswith(top + "/"):
            print(f"unsafe: {m.name} -> {t} (escapes to {resolved})"); sys.exit(1)
PYEOF
            then
                _tiles_safe=1
            fi
        fi
        if [ "$_tiles_safe" -eq 1 ]; then
            if timeout 1800 gunzip -c "$SELECTED_TILES" | sudo tar --no-same-owner --no-same-permissions -xf - -C "$PROJECT_DIR" 2>/dev/null; then
                sudo chown -R www-data:www-data "$PROJECT_DIR/tiles"
                _tiles_ok=1
            fi
        fi
    fi

    if [ "$_tiles_ok" -eq 1 ]; then
        TILES_STATUS="✅ $(basename "$SELECTED_TILES")"
        echo -e "${GREEN}✓ Map tiles restored${NC}"
    else
        TILES_STATUS="❌ $(basename "$SELECTED_TILES")"
        RESTORE_RESULT=1
        echo -e "${RED}✗ Map tiles restore failed!${NC}"
    fi
fi
echo ""

# ==== STEP 7: Restore database ====

DB_STATUS="⏭️ Skipped"

if [ -n "$SELECTED_DB" ]; then
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[3] Restoring database...${NC}"
    else
        echo "Restoring database..."
    fi

    COUNT_BEFORE=$(mysql "$DB_NAME" -se "SELECT COUNT(*) FROM ${MODX_TABLE_PREFIX}site_content;" 2>/dev/null || echo "0")
    LAST_EDIT_BEFORE=$(mysql "$DB_NAME" -se "SELECT FROM_UNIXTIME(MAX(editedon)) FROM ${MODX_TABLE_PREFIX}site_content;" 2>/dev/null || true)

    # Stream DB restore directly — no temp file; stderr goes to a log so
    # failures are diagnosable (no 2>/dev/null masking).
    if timeout 1800 gunzip -c "$SELECTED_DB" | mysql "$DB_NAME" 2>"$DB_IMPORT_LOG"; then
        rm -f "$DB_IMPORT_LOG"
        mysql "$DB_NAME" -e "TRUNCATE TABLE ${MODX_TABLE_PREFIX}session;" 2>/dev/null || true

        COUNT_AFTER=$(mysql "$DB_NAME" -se "SELECT COUNT(*) FROM ${MODX_TABLE_PREFIX}site_content;" 2>/dev/null || echo "0")
        LAST_EDIT_AFTER=$(mysql "$DB_NAME" -se "SELECT FROM_UNIXTIME(MAX(editedon)) FROM ${MODX_TABLE_PREFIX}site_content;" 2>/dev/null)

        DIFF=$((COUNT_AFTER - COUNT_BEFORE))
        DIFF_STR=""
        [ $DIFF -gt 0 ] && DIFF_STR=" (+$DIFF)"
        [ $DIFF -lt 0 ] && DIFF_STR=" ($DIFF)"

        ROLLBACK_STR=""
        if [ -n "$LAST_EDIT_BEFORE" ] && [ "$LAST_EDIT_BEFORE" != "NULL" ] &&
            [ -n "$LAST_EDIT_AFTER" ] && [ "$LAST_EDIT_AFTER" != "NULL" ]; then
            TIMESTAMP_BEFORE=$(date -d "$LAST_EDIT_BEFORE" +%s 2>/dev/null)
            TIMESTAMP_AFTER=$(date -d "$LAST_EDIT_AFTER" +%s 2>/dev/null)
            if [ -n "$TIMESTAMP_BEFORE" ] && [ -n "$TIMESTAMP_AFTER" ]; then
                TIME_DIFF=$((TIMESTAMP_BEFORE - TIMESTAMP_AFTER))
                if [ $TIME_DIFF -gt 0 ]; then
                    DAYS=$((TIME_DIFF / 86400))
                    HOURS=$(((TIME_DIFF % 86400) / 3600))
                    if [ $DAYS -gt 0 ]; then
                        ROLLBACK_STR=" ⚠️ Rollback ${DAYS}d ${HOURS}h"
                    elif [ $HOURS -gt 0 ]; then
                        ROLLBACK_STR=" ⚠️ Rollback ${HOURS}h"
                    else
                        ROLLBACK_STR=" ⚠️ Rollback"
                    fi
                    if [ "$MODE" = "interactive" ]; then
                        echo -e "${YELLOW}⚠️  Warning: restored data is older than current!${NC}"
                    fi
                fi
            fi
        fi

        DB_STATUS="✅ $(basename "$SELECTED_DB")$DIFF_STR$ROLLBACK_STR"
        echo -e "${GREEN}✓ Database restored, sessions cleared${NC}"
    else
        DB_STATUS="❌ Import error"
        echo -e "${RED}✗ Database restore failed!${NC}"
        [ -s "$DB_IMPORT_LOG" ] && {
            echo -e "${YELLOW}\n— import error (tail):${NC}"
            tail -n 20 "$DB_IMPORT_LOG"
        }

        # Auto-rollback: re-import the pre-restore snapshot so the DB is
        # left in a known-good state instead of a half-imported one.
        if [ "$DB_SNAPSHOT_OK" -eq 1 ] && [ -s "$BACKUP_DB_FILE" ]; then
            echo -e "${YELLOW}\n↪ Rolling back to pre-restore snapshot...${NC}"
            if timeout 600 gunzip -c "$BACKUP_DB_FILE" | mysql "$DB_NAME" 2>>"$DB_IMPORT_LOG"; then
                DB_STATUS="❌ Import error — Rollback OK (snapshot restored)"
                RESTORE_RESULT=1
                echo -e "${GREEN}✓ Rollback to pre-restore snapshot succeeded${NC}"
            else
                DB_STATUS="❌ Import error + rollback failed (manual intervention required)"
                RESTORE_RESULT=1
                echo -e "${RED}✗ Rollback FAILED — DB may be in a broken/half-imported state.${NC}"
                echo -e "${YELLOW}— rollback error (tail):${NC}"
                tail -n 20 "$DB_IMPORT_LOG"
            fi
        else
            DB_STATUS="❌ Import error (no usable snapshot for rollback). Manual intervention required."
            RESTORE_RESULT=1
            echo -e "${RED}✗ No pre-restore snapshot available — DB may be corrupted.${NC}"
        fi
    fi
else
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[3] Skipping database restore.${NC}"
    fi
fi
echo ""

# ==== STEP 7.5: Restore Redis (if available) ====

REDIS_STATUS="⏭️ Skipped"

if [[ "$RESTORE_PROJECT" -eq 1 && "$RESTORE_DB" -eq 1 ]] && [[ -f "$SELECTED_REDIS" ]]; then
    if [ "$MODE" = "interactive" ]; then
        echo -e "${YELLOW}[4] Restoring Redis sessions...${NC}"
    else
        echo "Restoring Redis..."
    fi

    # Stop Redis BEFORE copying. Copying over a live dump.rdb and then
    # restarting is a race: on SIGTERM Redis performs a shutdown save (Ubuntu
    # default save points), which overwrites the file we just copied — silently
    # no-oping the restore. Correct order: stop → copy → chown → start.
    if sudo systemctl stop redis-server >/dev/null 2>&1; then
        :
    else
        echo -e "${YELLOW}  ⚠ Redis was not running (stopping skipped)${NC}"
    fi

    if sudo cp "$SELECTED_REDIS" /var/lib/redis/dump.rdb 2>/dev/null &&
        sudo chown redis:redis /var/lib/redis/dump.rdb 2>/dev/null &&
        sudo systemctl start redis-server 2>/dev/null; then
        REDIS_STATUS="✅ $(basename "$SELECTED_REDIS")"
        echo -e "${GREEN}✓ Redis restored${NC}"
    else
        # Bring Redis back up even if the copy failed, then report the failure.
        sudo systemctl start redis-server >/dev/null 2>&1 || true
        REDIS_STATUS="❌ Error"
        RESTORE_RESULT=1
        echo -e "${RED}✗ Redis restore failed!${NC}"
    fi
fi
echo ""

# ==== STEP 8: Clear cache and permissions ====

if [ "$MODE" = "interactive" ]; then
    echo -e "${YELLOW}[5] Clearing cache and setting permissions...${NC}"
else
    echo "Clearing cache..."
fi

sudo mkdir -p "$PROJECT_DIR/core/cache/logs"
[[ -d "$PROJECT_DIR/core/cache" ]] && shopt -s nullglob && sudo rm -rf "$PROJECT_DIR/core/cache"/* && shopt -u nullglob
sudo chown -R www-data:www-data "$PROJECT_DIR/core/cache"
sudo chmod -R 775 "$PROJECT_DIR/core/cache"
echo -e "${GREEN}✓ Cache cleared${NC}"
echo ""

# ==== STEP 9: Start services ====

if [ "$MODE" = "interactive" ]; then
    echo -e "${YELLOW}[6] Starting services...${NC}"
else
    echo "Starting services..."
fi

SITE_STATUS="⏭️ Not checked"
RESTORE_RESULT=${RESTORE_RESULT:-0}

if sudo systemctl start "$PHP_FPM" "$WEB_SERVICE" 2>&1; then
    SERVICES_STOPPED=0
    echo -e "${GREEN}✓ Services started${NC}"
else
    echo -e "${RED}✗ Failed to start services${NC}"
    SITE_STATUS="❌ Services failed to start"
    RESTORE_RESULT=1
fi
sleep 3

HTTP_CODE=$(curl -sk --max-time 20 --resolve "${SITE_DOMAIN:-localhost}:443:127.0.0.1" "$SITE_URL" -o /dev/null -w "%{http_code}") || HTTP_CODE="000"
if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "301" ]; then
    SITE_STATUS="✅ HTTP $HTTP_CODE"
    echo -e "${GREEN}✓ Site is up (HTTP $HTTP_CODE)${NC}"
else
    SITE_STATUS="❌ HTTP $HTTP_CODE"
    echo -e "${RED}✗ Site returned HTTP $HTTP_CODE${NC}"
    RESTORE_RESULT=1
fi
echo ""

# Only let cleanup_trap delete the pre-restore snapshot on a fully clean run.
[ "${RESTORE_RESULT:-0}" -eq 0 ] && SNAPSHOT_SAFE_TO_DELETE=1

# ==== Summary ====

ELAPSED=$(($(date +%s) - START_TIME))

ELAPSED_DISPLAY="Time: ${ELAPSED}s"
echo ""
echo "Project: $PROJECT_STATUS"
echo "DB: $DB_STATUS"
echo "Redis: $REDIS_STATUS"
echo "Tiles: $TILES_STATUS"
echo "Site: $SITE_STATUS"
echo "$ELAPSED_DISPLAY"

if [ "$MODE" = "interactive" ]; then
    print_header "Restore complete (${ELAPSED}s)"
fi

if [ "${RESTORE_RESULT:-0}" -eq 1 ]; then
    MSG="❌ <b>[$ENV_DISPLAY] DreamSeed Restore FAILED</b>"
else
    MSG="✅ <b>[$ENV_DISPLAY] DreamSeed Restore</b>"
fi

MSG="$MSG

📝 <b>Project:</b> $PROJECT_STATUS
🗄️ <b>DB:</b> $DB_STATUS
🗺️ <b>Tiles:</b> $TILES_STATUS
🌐 <b>Site:</b> $SITE_STATUS
⏱️ <b>Time:</b> <code>${ELAPSED}</code>s"

if [[ "$DB_STATUS" == *"Rollback"* ]]; then
    MSG="$MSG

⚠️ <b>Data rollback — verify carefully!</b>"
fi

send_tg "$MSG" || true
exit "${RESTORE_RESULT:-0}"
