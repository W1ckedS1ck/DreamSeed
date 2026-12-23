#!/bin/bash
set -euo pipefail

# Path for cron
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Validate required commands (against the cron PATH above, not the caller's)
for cmd in find rclone du cut date grep curl jq; do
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

# Parse report type
REPORT_TYPE="${1:-daily}" # daily or weekly

# ==== Settings ====
BACKUP_DIR="${BACKUP_DIR:-/home/ubuntu/backups}"
RCLONE_REMOTE="${RCLONE_REMOTE:-gdrive-crypt}"
LOCAL_PROJ_KEEP="${BACKUP_PROJECT_KEEP:-${PROJECT_KEEP:-5}}"
LOCAL_DB_KEEP="${BACKUP_DB_KEEP:-${DB_KEEP:-15}}"
LOCAL_TILES_KEEP="${BACKUP_TILES_KEEP:-${TILES_KEEP:-3}}"

ENV=$(detect_env)
ENV_DISPLAY=$(format_env_display "$ENV")
REMOTE_BASE="DreamSeed/backups"

# Get counts and files
PROJ_FILES=$(list_backups "$BACKUP_DIR/project" 'DreamSeed_*.tar.gz' | head -24)
DB_FILES=$(list_backups "$BACKUP_DIR/db" 'db_*.sql.gz' | head -24)

PROJ_COUNT=$(list_backups "$BACKUP_DIR/project" 'DreamSeed_*.tar.gz' | wc -l)
DB_COUNT=$(list_backups "$BACKUP_DIR/db" 'db_*.sql.gz' | wc -l)
TILES_COUNT=$(list_backups "$BACKUP_DIR/tiles" 'DreamSeed_tiles_*.tar.gz' | wc -l)

# rclone exit code is captured so a failed listing is reported as "?" rather
# than silently looking identical to "genuinely zero cloud backups" (M9).
_rclone_err=0
_proj_list=$(rclone lsf "$RCLONE_REMOTE:$REMOTE_BASE/project${ENV}/" --files-only 2>/dev/null | sort) || _rclone_err=1
_db_list=$(rclone lsf "$RCLONE_REMOTE:$REMOTE_BASE/db${ENV}/" --files-only 2>/dev/null | sort) || _rclone_err=1
_tiles_list=$(rclone lsf "$RCLONE_REMOTE:$REMOTE_BASE/tiles${ENV}/" --files-only 2>/dev/null | sort) || _rclone_err=1
if [ "$_rclone_err" -eq 1 ]; then
    CLOUD_PROJ="?"
    CLOUD_DB="?"
    CLOUD_TILES="?"
    LAST_GDRIVE_PROJ=""
    LAST_GDRIVE_DB=""
    LAST_GDRIVE_TILES=""
else
    CLOUD_PROJ=$(printf '%s' "$_proj_list" | grep -c '.' || true)
    CLOUD_DB=$(printf '%s' "$_db_list" | grep -c '.' || true)
    CLOUD_TILES=$(printf '%s' "$_tiles_list" | grep -c '.' || true)
    LAST_GDRIVE_PROJ=$(format_name "$(printf '%s' "$_proj_list" | tail -1)")
    LAST_GDRIVE_DB=$(format_name "$(printf '%s' "$_db_list" | tail -1)")
    LAST_GDRIVE_TILES=$(printf '%s' "$_tiles_list" | tail -1)
fi

# ==== DAILY REPORT ====
SEND_OK=0
if [ "$REPORT_TYPE" = "daily" ]; then
    _du_out=$(du -h "$(echo "$PROJ_FILES" | head -1)" 2>/dev/null) && PROJ_1_SIZE=$(echo "$_du_out" | cut -f1) || PROJ_1_SIZE="ERROR"
    _du_out=$(du -h "$(echo "$DB_FILES" | head -1)" 2>/dev/null) && DB_1_SIZE=$(echo "$_du_out" | cut -f1) || DB_1_SIZE="ERROR"
    _du_out=$(du -h "$(echo "$DB_FILES" | sed -n '2p')" 2>/dev/null) && DB_2_SIZE=$(echo "$_du_out" | cut -f1) || DB_2_SIZE="ERROR"

    PROJ_1=$(format_name "$(echo "$PROJ_FILES" | head -1)")
    DB_1=$(format_name "$(echo "$DB_FILES" | head -1)")
    DB_2=$(format_name "$(echo "$DB_FILES" | sed -n '2p')")

    MSG="<b>DAILY REPORT</b>
$(date +%d.%m) - $ENV_DISPLAY"

    if [ "$PROJ_COUNT" -ge 1 ]; then
        MSG+="

✅ Project: $PROJ_COUNT / $LOCAL_PROJ_KEEP"
    else
        MSG+="

⚠️ Project: $PROJ_COUNT / $LOCAL_PROJ_KEEP"
    fi
    [ -n "$PROJ_1" ] && MSG+="
- Last: $PROJ_1 ($PROJ_1_SIZE)"

    if [ "$DB_COUNT" -ge 12 ]; then
        MSG+="

✅ DB: $DB_COUNT / $LOCAL_DB_KEEP"
    else
        MSG+="

⚠️ DB: $DB_COUNT / $LOCAL_DB_KEEP"
    fi
    [ -n "$DB_1" ] && MSG+="
- Last: $DB_1 ($DB_1_SIZE)"
    [ -n "$DB_2" ] && MSG+="
- Prev: $DB_2 ($DB_2_SIZE)"

    MSG+="

☁️ GDrive: $CLOUD_PROJ project, $CLOUD_DB db"
    [ -n "$LAST_GDRIVE_PROJ" ] && MSG+="
- Last project: $LAST_GDRIVE_PROJ"
    [ -n "$LAST_GDRIVE_DB" ] && MSG+="
- Last db: $LAST_GDRIVE_DB"

    MSG+="

🗺️ Tiles: $TILES_COUNT / $LOCAL_TILES_KEEP local, $CLOUD_TILES cloud"
    [ -n "$LAST_GDRIVE_TILES" ] && MSG+="
- Last tiles: $LAST_GDRIVE_TILES"

    # Empty output = Google Ads not configured yet; failure = note it, keep the report
    GADS_BLOCK=$("$SCRIPT_DIR/google_ads_report.sh") || GADS_BLOCK="⚠️ Google Ads: unavailable (see server log)"
    [ -n "$GADS_BLOCK" ] && MSG+="

📣 $GADS_BLOCK"

    MSG+="

$(date '+%d.%m.%Y %H:%M')"

    if send_tg "$MSG"; then SEND_OK=1; fi

# ==== WEEKLY REPORT ====
elif [ "$REPORT_TYPE" = "weekly" ]; then
    MSG="<b>WEEKLY REPORT</b>
$(date -d '-7 days' +%d.%m)-$(date +%d.%m) - $ENV_DISPLAY"

    if [ "$PROJ_COUNT" -ge 1 ]; then
        MSG+="

✅ Local: $PROJ_COUNT project, $DB_COUNT db"
    else
        MSG+="

⚠️ Local: $PROJ_COUNT project, $DB_COUNT db"
    fi

    MSG+="
☁️ GDrive: $CLOUD_PROJ project, $CLOUD_DB db"

    [ -n "$LAST_GDRIVE_PROJ" ] && MSG+="
- Last project: $LAST_GDRIVE_PROJ"
    [ -n "$LAST_GDRIVE_DB" ] && MSG+="
- Last db: $LAST_GDRIVE_DB"

    MSG+="

🗺️ Tiles: $TILES_COUNT local, $CLOUD_TILES cloud"
    [ -n "$LAST_GDRIVE_TILES" ] && MSG+="
- Last tiles: $LAST_GDRIVE_TILES"

    MSG+="

$(date '+%d.%m.%Y %H:%M')"

    if send_tg "$MSG"; then SEND_OK=1; fi

else
    echo "Usage: $0 {daily|weekly}"
    exit 1
fi

if [[ "$REPORT_TYPE" == "daily" ]]; then
    _bs_key="${BETTERUPTIME_REPORT_DAILY_KEY:-}"
elif [[ "$REPORT_TYPE" == "weekly" ]]; then
    _bs_key="${BETTERUPTIME_REPORT_WEEKLY_KEY:-}"
fi
# Heartbeat only after a successful send: a failed Telegram call must not tell
# Better Stack the report job is healthy.
if [ "$SEND_OK" -eq 1 ]; then
    ping_heartbeat "$_bs_key" || true
fi
