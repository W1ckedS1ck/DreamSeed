#!/bin/bash
# shellcheck disable=SC2034  # LOG_FILE is read by log() in scripts/common_functions.sh
set -euo pipefail

for cmd in curl tar gzip find mysqldump; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "ERROR: '$cmd' not found in PATH"
        exit 1
    }
done

# ==== Load shared functions ====
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common_functions.sh
source "$SCRIPT_DIR/common_functions.sh"
load_env "$SCRIPT_DIR/.env"

# ==== Settings ====
PROJECT_DIR="${PROJECT_DIR:-/var/www/html}"
BACKUP_DIR="${BACKUP_DIR:-/home/ubuntu/backups}"
PROJECT_FP_FILE="$BACKUP_DIR/.project_fingerprint"

PROJECT_KEEP="${BACKUP_PROJECT_KEEP:-${PROJECT_KEEP:-5}}"
DB_KEEP="${BACKUP_DB_KEEP:-${DB_KEEP:-15}}"
TILES_KEEP="${BACKUP_TILES_KEEP:-${TILES_KEEP:-3}}"

# Tiles are large and rarely change — keep them out of the project archive.
TILES_DIR="${PROJECT_DIR}/tiles"

DOMAIN="${DOMAIN:-unknown}"

DATE=$(date +%F_%H-%M)
PROJECT_BACKUP="$BACKUP_DIR/project/DreamSeed_$DATE.tar.gz"
DB_BACKUP="$BACKUP_DIR/db/db_${DB_NAME}_$DATE.sql.gz"

mkdir -p "$BACKUP_DIR/project" "$BACKUP_DIR/db" "$BACKUP_DIR/tiles" "$BACKUP_DIR/logs"
# Local archives hold an UNENCRYPTED DB dump + site files; cloud copies are
# rclone-crypt but local ones are not. Restrict to owner as a minimum bar.
chmod 700 "$BACKUP_DIR"
LOG_FILE="$BACKUP_DIR/logs/backup_$(date +%Y-%m-%d).log"

ENV=$(detect_env)
ENV_DISPLAY_ESCAPED=$(format_env_escaped "$ENV")

log_ts "⏱ Backup started — $ENV"

TMP_DB_BACKUP=""
PROJECT_TMP=""
TILES_TMP=""

# ==== Lock against parallel runs ====
_cleanup_tmp() {
    rm -f "${PROJECT_TMP:-}" "${TMP_DB_BACKUP:-}" "${TILES_TMP:-}" 2>/dev/null || true
}
trap '_cleanup_tmp; exec 9>&-' EXIT
# INT/TERM: remove partial .tmp files and exit 128+signal, so cron/systemd see
# an interruption (the EXIT trap then runs cleanup once more, which is safe).
trap '_cleanup_tmp; log_ts "⚠️ Backup interrupted (SIGINT)"; exit 130' INT
trap '_cleanup_tmp; log_ts "⚠️ Backup interrupted (SIGTERM)"; exit 143' TERM
# Cron runs with HOME=/home/ubuntu, `sudo bash` with HOME=/root (SUDO_USER=ubuntu):
# resolve the invoking user's home so both take the SAME lock.
_lock_home() {
    local h=""
    if [[ -n "${SUDO_USER:-}" ]]; then
        h=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6) || true
    fi
    printf '%s' "${h:-${HOME:-/tmp}}"
}
LOCK_DIR="$(_lock_home)/.locks"
mkdir -p "$LOCK_DIR" && chmod 700 "$LOCK_DIR"
LOCK_FILE="$LOCK_DIR/smart_backup.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
    echo "Backup already running (lock: $LOCK_FILE)" >&2
    exit 1
fi

# Cron heartbeat — always fires, even if backup fails
export_metric "cron_last_run_backup{instance=\"$DOMAIN\"} $(date +%s)"

# ==== Validate MODX_TABLE_PREFIX ====
MODX_TABLE_PREFIX="${MODX_TABLE_PREFIX:-modx_}"
if ! [[ "$MODX_TABLE_PREFIX" =~ ^[a-z0-9_]+$ ]]; then
    echo "ERROR: MODX_TABLE_PREFIX contains invalid characters: '$MODX_TABLE_PREFIX'" >&2
    exit 1
fi

# ==== Validate DB_NAME (used in mysqldump --ignore-table, SQL queries) ====
if ! [[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
    echo "ERROR: DB_NAME contains invalid characters: '$DB_NAME'" >&2
    exit 1
fi

# ==== Pre-flight: disk space check ====
AVAILABLE_MB=$(df "$BACKUP_DIR" 2>/dev/null | tail -1 | awk '{printf "%.0f", $4/1024}' || true)
if ! [[ "$AVAILABLE_MB" =~ ^[0-9]+$ ]]; then
    log_ts "❌ Cannot parse free disk space from df output: '${AVAILABLE_MB}'"
    exit 1
fi
if [ "$AVAILABLE_MB" -lt 500 ]; then
    MSG="🔴 <b>BACKUP BLOCKED</b> — $ENV_DISPLAY_ESCAPED
Disk space critical: ${AVAILABLE_MB}MB available (need ≥500MB)
Cleanup old backups or expand disk."
    send_tg "$MSG" || true
    log_ts "❌ Disk space critical: ${AVAILABLE_MB}MB"
    exit 1
fi

# ==== Project backup (only if changed) ====
# Change detection = metadata fingerprint (path+size+mtime, sha256), the same
# mechanism tiles use. Unlike the old `-newer marker` check this also catches
# deletions, renames and restores that preserve old mtimes. The fingerprint is
# written only after a successful backup, so a failed run is retried next time.
PROJECT_STATUS=""

PROJECT_FP_NOW=$({ sudo find "$PROJECT_DIR" -type f \
    ! -path "*/core/cache/*" \
    ! -path "*/core/backup/*" \
    ! -path "*/tiles/*" \
    -printf '%P\t%s\t%T@\n' 2>/dev/null || true; } | LC_ALL=C sort | sha256sum | cut -c1-16)
PROJECT_FP_OLD=$(cat "$PROJECT_FP_FILE" 2>/dev/null || echo "")

if [[ -n "$PROJECT_FP_OLD" && "$PROJECT_FP_NOW" == "$PROJECT_FP_OLD" ]]; then
    log_ts "Change check: unchanged (fp $PROJECT_FP_NOW)"
    PROJECT_STATUS="ℹ️ Project unchanged, backup skipped"
else
    log_ts "Change check: modified (fp ${PROJECT_FP_OLD:-none} -> $PROJECT_FP_NOW)"
    PROJECT_TMP="$(mktemp "$BACKUP_DIR/project/.tmp_project_XXXXXX.tar.gz")"
    if timeout 1800 sudo tar -czf "$PROJECT_TMP" \
        --exclude="$(basename "$PROJECT_DIR")/core/cache" \
        --exclude="$(basename "$PROJECT_DIR")/core/backup" \
        --exclude="$(basename "$PROJECT_DIR")/tiles/*" \
        --exclude="$(basename "$PROJECT_DIR")/*.bak" \
        --exclude="$(basename "$PROJECT_DIR")/*.bak.*" \
        --exclude="$(basename "$PROJECT_DIR")/*~" \
        --exclude="$(basename "$PROJECT_DIR")/*.swp" \
        --exclude="$(basename "$PROJECT_DIR")/*.DS_Store" \
        --exclude="$(basename "$PROJECT_DIR")/index.nginx-debian.html" \
        -C "$(dirname "$PROJECT_DIR")" "$(basename "$PROJECT_DIR")" 2>/dev/null &&
        timeout 300 sudo tar -tzf "$PROJECT_TMP" >/dev/null 2>&1; then
        sudo mv "$PROJECT_TMP" "$PROJECT_BACKUP"
        sudo chown ubuntu:ubuntu "$PROJECT_BACKUP" 2>/dev/null || true
        log_ts "Project backup OK: $PROJECT_BACKUP"
        PROJECT_STATUS="✅ Project backed up"
        rotate_files "$BACKUP_DIR/project/DreamSeed_*.tar.gz" "$PROJECT_KEEP"
        printf '%s\n' "$PROJECT_FP_NOW" > "$PROJECT_FP_FILE"
    else
        rm -f "$PROJECT_TMP"
        PROJECT_STATUS="❌ Project backup failed"
    fi
fi

log_ts "Project: $PROJECT_STATUS"

# ==== Map tiles backup (separate artifact, only when changed) ====
# Name embeds a tree hash → unchanged tiles are neither re-tarred nor re-uploaded.
TILES_STATUS=""
if [[ -d "$TILES_DIR" ]]; then
    TILES_HASH=$({ sudo find "$TILES_DIR" -type f -printf '%P\t%s\t%T@\n' 2>/dev/null || true; } | LC_ALL=C sort | sha256sum | cut -c1-16)
    TILES_BACKUP="$BACKUP_DIR/tiles/DreamSeed_tiles_${TILES_HASH}.tar.gz"
    if [[ -f "$TILES_BACKUP" ]]; then
        TILES_STATUS="ℹ️ Tiles unchanged ($(basename "$TILES_BACKUP"))"
    else
        TILES_TMP="$(mktemp "$BACKUP_DIR/tiles/.tmp_tiles_XXXXXX.tar.gz")"
        if timeout 1800 sudo tar -czf "$TILES_TMP" -C "$PROJECT_DIR" tiles 2>/dev/null &&
            timeout 300 sudo tar -tzf "$TILES_TMP" >/dev/null 2>&1; then
            sudo mv "$TILES_TMP" "$TILES_BACKUP"
            sudo chown ubuntu:ubuntu "$TILES_BACKUP" 2>/dev/null || true
            TILES_TMP=""
            TILES_STATUS="✅ Tiles backed up ($(basename "$TILES_BACKUP"))"
            rotate_files "$BACKUP_DIR/tiles/DreamSeed_tiles_*.tar.gz" "$TILES_KEEP"
        else
            rm -f "$TILES_TMP"
            TILES_TMP=""
            TILES_STATUS="❌ Tiles backup failed"
        fi
    fi
else
    TILES_STATUS="ℹ️ Tiles dir not present"
fi
log_ts "Tiles: $TILES_STATUS"

# ==== Database backup (always) ====
# Using .my.cnf — credentials not passed as arguments
DB_STATUS=""

TMP_DB_BACKUP="$(mktemp "$BACKUP_DIR/db/.tmp_db_XXXXXX.sql.gz")"
# pipefail off: DUMP_RC must keep BOTH statuses (mysqldump may fail while gzip
# succeeds). -e off too: a gzip failure (disk full) would otherwise abort the
# script before DUMP_RC is read — no log line, no Telegram alert.
set +o pipefail
set +e
timeout 1800 mysqldump --single-transaction --routines --events --triggers \
    --ignore-table="${DB_NAME}.${MODX_TABLE_PREFIX:-modx_}session" \
    "$DB_NAME" | gzip >"$TMP_DB_BACKUP"
DUMP_RC=("${PIPESTATUS[@]}")
set -e
set -o pipefail

if [ "${DUMP_RC[0]}" -eq 0 ] && [ "${DUMP_RC[1]}" -eq 0 ] && [ -s "$TMP_DB_BACKUP" ]; then
    mv "$TMP_DB_BACKUP" "$DB_BACKUP"
    # The upload cron runs as ubuntu. A root-run backup (duplicate cron entry)
    # would leave the dump 0600 root:root and every upload would fail with
    # "permission denied" — same hardening as project/redis below.
    sudo chown ubuntu:ubuntu "$DB_BACKUP" 2>/dev/null || true
    DB_STATUS="✅ Database backed up"
    rotate_files "$BACKUP_DIR/db/db_*.sql.gz" "$DB_KEEP"
else
    rm -f "$TMP_DB_BACKUP"
    TMP_DB_BACKUP=""
    if [ "${DUMP_RC[1]:-0}" -ne 0 ]; then
        DB_STATUS="❌ Database backup failed (gzip rc=${DUMP_RC[1]} — disk full?)"
    else
        DB_STATUS="❌ Database dump failed (mysqldump rc=${DUMP_RC[0]})"
    fi
fi
log_ts "DB: $DB_STATUS"

# ==== Redis backup (if available) ====
REDIS_STATUS=""
REDIS_KEEP="${BACKUP_REDIS_KEEP:-${REDIS_KEEP:-5}}"

if sudo test -f /var/lib/redis/dump.rdb; then
    mkdir -p "$BACKUP_DIR/redis"
    REDIS_BACKUP="$BACKUP_DIR/redis/redis_dump_$DATE.rdb"
    # Force a synchronous snapshot first so the copy reflects current data,
    # not whatever Redis last auto-saved. SAVE blocks until the dump is on
    # disk (BGSAVE is async and could be copied mid-flight) (M14).
    # Honest handling: if SAVE fails (e.g. Redis down), we still back up the
    # last known dump but report a FAILURE — never a silent "fresh" success.
    REDIS_SAVE_OK=0
    if sudo redis-cli SAVE >/dev/null 2>&1; then
        REDIS_SAVE_OK=1
    fi
    if sudo cp /var/lib/redis/dump.rdb "$REDIS_BACKUP" 2>/dev/null &&
        sudo chown ubuntu:ubuntu "$REDIS_BACKUP" 2>/dev/null; then
        if [ "$REDIS_SAVE_OK" -eq 1 ]; then
            log_ts "Redis backup OK: $REDIS_BACKUP"
            REDIS_STATUS="✅ Redis backed up"
        else
            REDIS_STATUS="❌ Redis SAVE failed — backed up last known dump"
            log_ts "Redis: $REDIS_STATUS"
        fi
        rotate_files "$BACKUP_DIR/redis/redis_dump_*.rdb" "$REDIS_KEEP"
    else
        REDIS_STATUS="❌ Redis backup failed"
        log_ts "Redis: $REDIS_STATUS"
    fi
else
    REDIS_STATUS="ℹ️ Redis not available"
    log_ts "Redis: $REDIS_STATUS"
fi

# ==== Telegram notification only on failure ====
if [[ "$PROJECT_STATUS" == "❌"* || "$DB_STATUS" == "❌"* || "$REDIS_STATUS" == "❌"* || "$TILES_STATUS" == "❌"* ]]; then
    MSG="====== ALERT ======
🔴 <b>BACKUP FAILED</b> — $ENV_DISPLAY_ESCAPED
"
    [[ "$PROJECT_STATUS" == "❌"* ]] && MSG+="$PROJECT_STATUS
"
    [[ "$DB_STATUS" == "❌"* ]] && MSG+="
$DB_STATUS"
    [[ "$REDIS_STATUS" == "❌"* ]] && MSG+="
$REDIS_STATUS"
    [[ "$TILES_STATUS" == "❌"* ]] && MSG+="
$TILES_STATUS"
    MSG+="
⏰ $(date '+%d.%m.%Y %H:%M')
=========================="
    send_tg "$MSG" || true
fi

if [[ "$PROJECT_STATUS" != "❌"* && "$DB_STATUS" != "❌"* && "$REDIS_STATUS" != "❌"* && "$TILES_STATUS" != "❌"* ]]; then
    export_metric "backup_last_success_timestamp{instance=\"$DOMAIN\"} $(date +%s)"
    # Ping external watchdog on success
    if [[ -n "${BETTERUPTIME_BACKUP_KEY:-}" ]]; then
        if ping_heartbeat "$BETTERUPTIME_BACKUP_KEY"; then
            log_ts "Heartbeat: ✅ sent"
        else
            log_ts "Heartbeat: ❌ failed"
        fi
    else
        log_ts "Heartbeat: ⏭ skipped (no BETTERUPTIME_BACKUP_KEY)"
    fi
else
    log_ts "Heartbeat: ⏭ skipped (backup failed)"
fi

rotate_files "$BACKUP_DIR/logs/backup_*.log" 30

# Honest exit code: any failed piece must be visible to cron/systemd, not just
# via TG/Better Stack. Alerting already happened above — this only fixes the code.
if [[ "$PROJECT_STATUS" == "❌"* || "$DB_STATUS" == "❌"* || "$REDIS_STATUS" == "❌"* || "$TILES_STATUS" == "❌"* ]]; then
    exit 1
fi
exit 0
