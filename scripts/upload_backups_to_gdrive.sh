#!/bin/bash
set -euo pipefail

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ==== Load shared functions ====
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common_functions.sh
source "$SCRIPT_DIR/common_functions.sh"
load_env "$SCRIPT_DIR/.env"

# ==== Lock against parallel runs (slow tile uploads can outlast the cron) ====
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
LOCK_FILE="$LOCK_DIR/upload_gdrive.lock"
exec 8>"$LOCK_FILE"
if ! flock -n 8; then
    echo "Upload already running (lock: $LOCK_FILE)" >&2
    exit 0
fi
# The shared cloud-listing temp file must not outlive a failed run (set -e exit).
trap 'rm -f "${CLOUD_LISTING_FILE:-}" 2>/dev/null || true' EXIT

# ==== Logging ====
LOG_DIR="${BACKUP_DIR:-/home/ubuntu/backups}/logs"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/upload_$(date +%Y-%m-%d).log"
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/dev/null"
exec >>"$LOG_FILE" 2>&1

# ==== Start time ====
START_TIME=$(date +%s)
DOMAIN="${DOMAIN:-$(hostname -f 2>/dev/null || echo "unknown")}"

log_ts "⏱ Upload started — environment suffix: $(detect_env)"

# Dev mirrors prod exactly (monitoring/backups/alerting); restore pulls prod paths.
# Do NOT add dev-vs-prod logic.

# ==== Settings ====
LOCAL_BACKUP_DIR="${BACKUP_DIR:-/home/ubuntu/backups}"
PROJECT_DIR="$LOCAL_BACKUP_DIR/project"
DB_DIR="$LOCAL_BACKUP_DIR/db"
REDIS_DIR="$LOCAL_BACKUP_DIR/redis"
TILES_DIR="$LOCAL_BACKUP_DIR/tiles"

RCLONE_REMOTE="${RCLONE_REMOTE:-gdrive-crypt}"

# Fail if crypt remote is not configured — plaintext fallback is a security risk
_remotes=$(rclone listremotes 2>/dev/null || true)
if ! grep -qF "${RCLONE_REMOTE}:" <<<"$_remotes"; then
    echo "ERROR: $RCLONE_REMOTE remote not found — backup encryption disabled"
    echo "ERROR: Set RCLONE_CRYPT_PASSWORD and redeploy to create crypt remote"
    exit 1
fi

# Validate rclone remote name
if ! [[ "$RCLONE_REMOTE" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo "ERROR: Invalid rclone remote name: $RCLONE_REMOTE (must be alphanumeric + underscore)"
    exit 1
fi

ENV_SUFFIX=$(detect_env)
ENV_DISPLAY_ESCAPED=$(format_env_escaped "$ENV_SUFFIX")
REMOTE_BASE="DreamSeed/backups"

MAX_PROJECT_BACKUPS="${CLOUD_PROJECT_KEEP:-10}"
MAX_DB_BACKUPS="${CLOUD_DB_KEEP:-100}"
MAX_REDIS_BACKUPS="${CLOUD_REDIS_KEEP:-10}"
MAX_TILES_BACKUPS="${CLOUD_TILES_KEEP:-3}"

HAS_ERROR=0
UPLOAD_MSG=""

# Upload every local backup that is not yet present in the cloud. Previously
# only the newest file per type was uploaded — a failed upload of an older
# file was never retried and got pruned locally, leaving a permanent gap in
# cloud history (M16).
upload_new_files() {
    local local_dir="$1" glob="$2" remote_dir="$3" timeout="$4" label="$5"
    local files base existing_present _cloud_prefix
    # Scope the per-section timeout to this function. An `export` leaked the
    # last section's value into later sections and into prune deletes.
    # shellcheck disable=SC2034 # read by rclone_retry via bash dynamic scoping
    local RCLONE_CMD_TIMEOUT="$timeout"
    files=$(find "$local_dir" -maxdepth 1 -type f -name "$glob" -printf '%f\n' 2>/dev/null | sort -r || true)
    [ -z "$files" ] && {
        echo "  $label: ⚠️ no backups found"
        return 0
    }

    existing_present=""
    if cloud_listing; then
        _cloud_prefix="${remote_dir#"$REMOTE_BASE"/}"
        existing_present=$(awk -v p="$_cloud_prefix" 'index($0,p)==1{print substr($0,length(p)+1)}' "$CLOUD_LISTING_FILE")
    fi

    while IFS= read -r base; do
        if grep -qxF "$base" <<< "$existing_present"; then
            continue
        fi
        local full="$local_dir/$base"
        echo "  $label: ⏫ $base ($(du -h "$full" | cut -f1))"
        if rclone_retry copy "$full" "$RCLONE_REMOTE:$remote_dir/" >/dev/null; then
            echo "  $label: ✅ uploaded"
        else
            echo "  $label: ❌ upload failed"
            UPLOAD_MSG+="❌ $label upload error: $base
"
            HAS_ERROR=1
        fi
    done <<<"$files"
}

# ==== 1. Upload map tiles FIRST (prod-only) ====
# Invariant: a cloud project archive without tiles must never appear before its
# tiles artifact — otherwise a restore in that window silently loses the map.
TILES_PENDING=0
if [[ -d "$TILES_DIR" && -z "$ENV_SUFFIX" ]]; then
    _err_before=$HAS_ERROR
    upload_new_files "$TILES_DIR" "DreamSeed_tiles_*.tar.gz" "$REMOTE_BASE/tiles${ENV_SUFFIX}/" 1800 "Tiles"
    [[ "$HAS_ERROR" -ne "$_err_before" ]] && TILES_PENDING=1
fi

# ==== 2. Upload project ====
if [[ "$TILES_PENDING" -eq 1 ]]; then
    echo "  Project: ⏭ skipped this run — tiles upload failed, keeping the old cloud archive"
else
    upload_new_files "$PROJECT_DIR" "DreamSeed_*.tar.gz" "$REMOTE_BASE/project${ENV_SUFFIX}/" 1800 "Project"
fi

# ==== 3. Upload database ====
upload_new_files "$DB_DIR" "db_*.sql.gz" "$REMOTE_BASE/db${ENV_SUFFIX}/" 1800 "DB"

# ==== 4. Upload Redis ====
if [[ -d "$REDIS_DIR" ]]; then
    upload_new_files "$REDIS_DIR" "redis_dump_*.rdb" "$REMOTE_BASE/redis${ENV_SUFFIX}/" 600 "Redis"
fi

# ==== 5. Clean old backups in cloud ====
prune_cloud_backups "project" "$MAX_PROJECT_BACKUPS" || UPLOAD_MSG+="⚠️ Project listing failed, cleanup skipped
"
prune_cloud_backups "db" "$MAX_DB_BACKUPS" || UPLOAD_MSG+="⚠️ DB listing failed, cleanup skipped
"
prune_cloud_backups "redis" "$MAX_REDIS_BACKUPS" || UPLOAD_MSG+="⚠️ Redis listing failed, cleanup skipped
"
prune_cloud_backups "tiles" "$MAX_TILES_BACKUPS" || UPLOAD_MSG+="⚠️ Tiles listing failed, cleanup skipped
"

# Trash cleanup once a day (cron runs hourly at :05) — each call is another
# Drive round-trip on a listing-driven command.
if [ "$(date +%H)" = "00" ]; then
    if timeout 60 rclone cleanup "$RCLONE_REMOTE:$REMOTE_BASE" 2>/dev/null; then
        echo "  Cleanup: ✅ trash emptied"
    else
        echo "  Cleanup: ⚠️ skipped (timeout or error)"
    fi
fi
rm -f "${CLOUD_LISTING_FILE:-}" 2>/dev/null || true
CLOUD_LISTING_FILE=""

# ==== 6. Rotate old logs (keep 30 days) ====
find "$LOG_DIR" -name 'upload_*.log' -mtime +30 -delete 2>/dev/null || true

if [[ "$HAS_ERROR" -eq 0 ]]; then
    export_metric "upload_last_success_timestamp{instance=\"$DOMAIN\"} $(date +%s)"
    [[ -n "${BETTERUPTIME_GDRIVE_KEY:-}" ]] && { ping_heartbeat "$BETTERUPTIME_GDRIVE_KEY" || true; }
    log_ts "✅ All uploads successful"
else
    log_ts "⚠️ Upload completed with errors"
fi

# ==== Suppress alert on fresh servers (<1h uptime — backup cron races with manual steps) ====
UPTIME=$(awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 999999)
if [ "$HAS_ERROR" -eq 1 ] && [ "$UPTIME" -lt 3600 ]; then
    log_ts "⚠️ Upload errors on a fresh server (<1h uptime) — Telegram alert suppressed"
    # Still fail so cron/Better Stack sees it (only the alert is suppressed).
    exit 1
fi

# ==== Send alert only on failure ====
if [ "$HAS_ERROR" -eq 1 ]; then
    END_TIME=$(date +%s)
    DURATION=$((END_TIME - START_TIME))
    MSG="====== ALERT ======
🔴 <b>UPLOAD FAILED</b> — $ENV_DISPLAY_ESCAPED

${UPLOAD_MSG}⏰ $(date '+%d.%m.%Y %H:%M')  ⏱ ${DURATION}s
=========================="
    send_tg "$MSG" || true
    # Honest exit code — cron/systemd must see the failure, not only TG/Better Stack.
    exit 1
fi
exit 0
