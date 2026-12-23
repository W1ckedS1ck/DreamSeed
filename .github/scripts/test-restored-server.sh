#!/bin/bash
# Test restored server services. Run from CI workflow.
# Usage: test-restored-server.sh <SERVER_IP>
# shellcheck disable=SC2029  # values sent to the remote shell are validated (DB_NAME, DOMAIN) or constant (SCRIPTS_DIR, script list)
set -euo pipefail

SERVER_IP="${1:?Usage: $0 <SERVER_IP>}"
DB_NAME="${DB_NAME:-modx_db}"
if [[ ! "$DB_NAME" =~ ^[a-zA-Z0-9_]+$ ]]; then
    echo "ERROR: DB_NAME contains invalid characters (got: '$DB_NAME')" >&2
    exit 1
fi
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/deploy_key}"
ssh() { command ssh -i "$SSH_KEY" "$@" 2>/dev/null; }

P=0 F=0 W=0
FAIL_ITEMS=""

pass() {
    echo "[PASS] $1"
    ((++P))
}
fail() {
    echo "[FAIL] $1"
    ((++F))
    [ -n "$FAIL_ITEMS" ] && FAIL_ITEMS="$FAIL_ITEMS, "
    FAIL_ITEMS="${FAIL_ITEMS}${1%% *}"
}
warn() {
    echo "[WARN] $1"
    ((++W))
}

# ==== Checks start ====

# --- MODX cache state ---
CACHE_STALE=$(ssh ubuntu@"$SERVER_IP" "find /var/www/html/core/cache/ -mmin -10 -type f 2>/dev/null | head -1 | wc -l" || echo 0)
if [ "$CACHE_STALE" -gt 0 ]; then pass "MODX cache populated after restore"; else warn "MODX cache empty or inaccessible"; fi

# --- Database ---
if ssh ubuntu@"$SERVER_IP" "systemctl is-active mariadb"; then pass "MariaDB running"; else fail "MariaDB"; fi
if ssh ubuntu@"$SERVER_IP" "mysql \"$DB_NAME\" -N -e 'SELECT 1'"; then pass "DB connect"; else fail "DB connect"; fi
ROWS=$(ssh ubuntu@"$SERVER_IP" "mysql \"$DB_NAME\" -N -e 'SELECT COUNT(*) FROM modx_site_content'" 2>/dev/null || echo 0)
echo "content_rows=$ROWS"
if [ "${ROWS:-0}" -gt 0 ]; then pass "Content rows: $ROWS"; else fail "No content rows"; fi

# --- Web server ---
if ssh ubuntu@"$SERVER_IP" "systemctl is-active nginx"; then pass "Nginx running"; else fail "Nginx"; fi
# The repo supports any PHP version, so detect the running unit instead of
# hardcoding php8.3-fpm.
PHP_FPM_UNIT=$(ssh ubuntu@"$SERVER_IP" "systemctl list-units --type=service --state=running --plain --no-legend | grep -oE '^php[0-9.]+-fpm\.service' | head -1" || true)
if [ -n "$PHP_FPM_UNIT" ]; then pass "PHP-FPM running ($PHP_FPM_UNIT)"; else fail "PHP-FPM"; fi
DOMAIN=$(ssh ubuntu@"$SERVER_IP" "grep -hs 'server_name' /etc/nginx/sites-available/*.conf 2>/dev/null | grep -v 'server_name _' | awk '{print \$2}' | tr -d ';' | head -1" 2>/dev/null || echo "localhost")
# DOMAIN comes from the restored server's nginx config and is interpolated into remote commands below.
if [[ -n "$DOMAIN" && ! "$DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
    echo "ERROR: DOMAIN contains invalid characters (got: '$DOMAIN')" >&2
    exit 1
fi
HTTPS_CODE=$(ssh ubuntu@"$SERVER_IP" "curl -sk --resolve '$DOMAIN:443:127.0.0.1' -o /dev/null -w '%{http_code}' 'https://$DOMAIN/'" 2>/dev/null || echo "000")
if [ "$HTTPS_CODE" = "200" ]; then pass "HTTPS 200"; else fail "HTTPS $HTTPS_CODE"; fi

# Nginx config syntax (needs sudo — ubuntu can't read Let's Encrypt keys,
# plain `nginx -t` fails with [emerg] Permission denied even when nginx is
# healthy and serving 200)
if ssh ubuntu@"$SERVER_IP" "sudo nginx -t 2>&1 | grep -q 'syntax is ok'"; then pass "Nginx config syntax OK"; else fail "Nginx config: syntax check failed"; fi

# --- MODX core ---
if ssh ubuntu@"$SERVER_IP" "test -f /var/www/html/core/config/config.inc.php"; then pass "Config exists"; else fail "Config missing"; fi
# Permissions come from the backup archive (chown -R www-data on restore), not
# from a template — so 640/660 are both valid. Real requirement: NOT
# world-readable (last octal digit 0) so other OS users can't read DB creds.
CONFIG_PERMS=$(ssh ubuntu@"$SERVER_IP" "stat -c '%a' /var/www/html/core/config/config.inc.php 2>/dev/null || echo ''")
CONFIG_OWNER=$(ssh ubuntu@"$SERVER_IP" "stat -c '%U' /var/www/html/core/config/config.inc.php 2>/dev/null || echo ''")
if [ -n "$CONFIG_PERMS" ] && [ "${CONFIG_PERMS: -1}" = "0" ]; then
    if [ "$CONFIG_OWNER" = "www-data" ]; then pass "Config permissions: $CONFIG_PERMS ($CONFIG_OWNER)"; else warn "Config owner: $CONFIG_OWNER (expected www-data)"; fi
else
    warn "Config permissions: ${CONFIG_PERMS:-N/A} (expected 640/660, not world-readable)"
fi
if ssh ubuntu@"$SERVER_IP" "test -d /var/www/html/assets"; then pass "Assets exists"; else fail "Assets missing"; fi

# --- PHP logs ---
PHP_ERRORS=$(ssh ubuntu@"$SERVER_IP" "sudo cat /var/log/php*-fpm.log 2>/dev/null | grep -ci 'PHP Fatal error' || true")
if [ "${PHP_ERRORS:-0}" -eq 0 ] 2>/dev/null; then pass "No PHP Fatal errors"; else warn "PHP Fatal errors: $PHP_ERRORS"; fi

# --- Monitoring stack ---
if ssh ubuntu@"$SERVER_IP" "curl -sf -o /dev/null http://127.0.0.1:8428/health"; then pass "VictoriaMetrics health"; else warn "VM health: FAIL"; fi

if ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9100/metrics 2>/dev/null | grep -q 'node_cpu'"; then pass "Node Exporter metrics"; else warn "Node Exporter: FAIL"; fi

# --- Security ---
F2B=$(ssh ubuntu@"$SERVER_IP" "systemctl is-active fail2ban" 2>/dev/null || echo "inactive")
if [ "$F2B" = "active" ]; then pass "fail2ban running"; else warn "fail2ban: $F2B"; fi

if ssh ubuntu@"$SERVER_IP" "grep -q 'MaxAuthTries 3' /etc/ssh/sshd_config.d/00-hardening.conf 2>/dev/null"; then pass "SSH hardening"; else warn "SSH hardening: FAIL"; fi

TBL=$(ssh ubuntu@"$SERVER_IP" "mysql \"$DB_NAME\" -N -e 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=\"$DB_NAME\"'" 2>/dev/null || echo 0)
if [ "${TBL:-0}" -ge 50 ]; then pass "DB tables: $TBL"; else warn "DB tables: ${TBL:-0} (expected 50+)"; fi

if ssh ubuntu@"$SERVER_IP" "systemctl is-active check-site.timer"; then pass "check_site.timer"; else fail "check_site.timer"; fi
if ssh ubuntu@"$SERVER_IP" "systemctl is-active check-services.timer"; then pass "check-services.timer"; else fail "check-services.timer"; fi

if ssh ubuntu@"$SERVER_IP" "systemctl is-active grafana-server"; then pass "Grafana running"; else warn "Grafana not running"; fi

VMAGENT=$(ssh ubuntu@"$SERVER_IP" "systemctl is-active vmagent" 2>/dev/null || echo "inactive")
if [ "$VMAGENT" = "active" ]; then pass "vmagent running"; else warn "vmagent: $VMAGENT"; fi

if ssh ubuntu@"$SERVER_IP" "systemctl is-active mysqld_exporter"; then pass "MySQLd Exporter running"; else warn "MySQLd Exporter not running"; fi

# Counters are per-remote-write-URL: sum every sample (as check_services.sh
# does) instead of taking the last value, so several URLs cannot cause a false
# red when all but one report zero.
VMAE=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:8429/metrics 2>/dev/null | awk '/^vmagent_remotewrite_errors_total/ {sum+=\$2; n++} END {if (n>0) print sum+0; else print \"NO_DATA\"}'" 2>/dev/null || echo "NO_DATA")
if [ "$VMAE" = "0" ]; then pass "vmagent remote write: 0 errors"; else fail "vmagent remote write errors: $VMAE"; fi

WEB_EXP=$(ssh ubuntu@"$SERVER_IP" "systemctl is-active nginx_exporter 2>/dev/null || systemctl is-active apache_exporter 2>/dev/null || echo inactive")
if [ "$WEB_EXP" = "active" ]; then pass "Web exporter running"; else warn "Web exporter: $WEB_EXP"; fi

CRON=$(ssh ubuntu@"$SERVER_IP" "crontab -l 2>/dev/null" || true)
if grep -q "smart_backup" <<< "$CRON"; then pass "Cron: hourly backup"; else fail "Cron: hourly backup missing"; fi
if grep -q "upload_backups_to_gdrive" <<< "$CRON"; then pass "Cron: daily gdrive upload"; else warn "Cron: daily gdrive upload missing"; fi
if grep -q "send_report.sh daily" <<< "$CRON"; then pass "Cron: daily report"; else warn "Cron: daily report missing"; fi
if grep -q "send_report.sh weekly" <<< "$CRON"; then pass "Cron: weekly report"; else warn "Cron: weekly report missing"; fi
if grep -q "verify_backups" <<< "$CRON"; then pass "Cron: backup verification"; else warn "Cron: backup verification missing"; fi
if grep -q "session-cleanup" <<< "$CRON"; then warn "Cron: session cleanup (unexpected — Redis handles sessions)"; else pass "Cron: no session cleanup (Redis handles sessions)"; fi

# --- Backup ---
SCRIPTS_DIR="/home/ubuntu/Scripts"
for script in smart_backup.sh upload_backups_to_gdrive.sh verify_backups.sh; do
    if ssh ubuntu@"$SERVER_IP" "test -f $SCRIPTS_DIR/$script"; then pass "Script: $script"; else fail "Script: $script missing"; fi
done

GDRIVE=$(ssh ubuntu@"$SERVER_IP" "rclone lsf gdrive-crypt:DreamSeed/backups/project/ --max-depth 1 2>/dev/null | grep . || rclone lsf gdrive:DreamSeed/backups/project/ --max-depth 1 2>/dev/null | sort -r | head -1 || echo NO_BACKUPS")
if [ "$GDRIVE" != "NO_BACKUPS" ]; then pass "GDrive backups: $(echo "$GDRIVE" | tr -d '\n')"; else fail "GDrive backups: not found"; fi

# --- Map tiles (separate backup artifact, excluded from the project archive) ---
# Accept local OR cloud: right after the cloud path is exercised the local copy
# may be gone and the hourly cron may not have re-created it yet.
if ssh ubuntu@"$SERVER_IP" "test -d /var/www/html/tiles"; then
    TILES_BACKUP=$(ssh ubuntu@"$SERVER_IP" "ls -1 /home/ubuntu/backups/tiles/DreamSeed_tiles_*.tar.gz 2>/dev/null | head -1 || echo ''")
    TILES_CLOUD=$(ssh ubuntu@"$SERVER_IP" "rclone lsf gdrive-crypt:DreamSeed/backups/tiles/ --max-depth 1 2>/dev/null | wc -l" || echo 0)
    echo "cloud_tiles=${TILES_CLOUD:-0}"
    if [ -n "$TILES_BACKUP" ]; then
        pass "Tiles backup exists: $(basename "$TILES_BACKUP")"
    elif [ "${TILES_CLOUD:-0}" -gt 0 ]; then
        pass "Tiles backup: in cloud (${TILES_CLOUD} file(s))"
    else
        # Hard failure: the site ships map tiles but neither the local nor the
        # prod cloud tiles artifact exists. A real rollback from GDrive would
        # silently lose the map, so this must not pass as a mere warning.
        fail "Tiles dir present but no local/cloud tiles backup — GDrive rollback would lose the map"
    fi
else
    echo "cloud_tiles=no_local_tiles_dir"
fi

# Dev = Prod: the bot must be ACTIVE on prod and INACTIVE elsewhere (a second
# getUpdates poller would Conflict-kill prod's) — invert the expectation per env.
TG_STATE=$(ssh ubuntu@"$SERVER_IP" "systemctl is-active telegram-bot 2>/dev/null" || echo inactive)
if [ "$TG_STATE" = "active" ]; then
    if [[ "${DOMAIN:-}" == *vitalikuts* ]]; then
        fail "Telegram bot ACTIVE on non-prod (would Conflict-kill prod poller)"
    else
        pass "Telegram bot running"
    fi
else
    if [[ "${DOMAIN:-}" == *vitalikuts* ]]; then
        pass "Telegram bot inactive (non-prod by design)"
    else
        warn "Telegram bot not running"
    fi
fi

if ssh ubuntu@"$SERVER_IP" "sudo fail2ban-client status modx-admin 2>/dev/null | grep -q 'Total banned'"; then pass "fail2ban modx-admin jail"; else warn "fail2ban modx-admin: disabled (behind CF)"; fi
if ssh ubuntu@"$SERVER_IP" "sudo fail2ban-client status grafana 2>/dev/null | grep -q 'Total banned'"; then pass "fail2ban grafana jail"; else fail "fail2ban grafana jail missing"; fi

# --- Redis ---
if ssh ubuntu@"$SERVER_IP" "systemctl is-active redis-server"; then pass "Redis server running"; else fail "Redis server"; fi
REDIS_EXP=$(ssh ubuntu@"$SERVER_IP" "systemctl is-active redis_exporter 2>/dev/null || echo inactive")
if [ "$REDIS_EXP" = "active" ]; then pass "Redis exporter running"; else warn "Redis exporter: $REDIS_EXP"; fi

REDIS_BACKUP=$(ssh ubuntu@"$SERVER_IP" "ls -1 /home/ubuntu/backups/redis/redis_dump_*.rdb 2>/dev/null | head -1 || echo ''")
if [ -n "$REDIS_BACKUP" ]; then
    pass "Redis backup exists: $(basename "$REDIS_BACKUP")"
else
    fail "Redis backup: not found"
fi

REDIS_CLOUD=$(ssh ubuntu@"$SERVER_IP" "rclone lsf gdrive-crypt:DreamSeed/backups/redis/ --max-depth 1 2>/dev/null | wc -l")
echo "redis_cloud_backups=$REDIS_CLOUD"

SHC=$(ssh ubuntu@"$SERVER_IP" "mysql -N \"$DB_NAME\" -e \"SELECT value FROM modx_system_settings WHERE \\\`key\\\` = 'session_handler_class'\" 2>/dev/null" || echo QUERY_FAILED)
if [ "$SHC" = "QUERY_FAILED" ]; then
    fail "session_handler_class: query failed (mysql error)"
    echo "session_handler_ok=query_error"
elif [ -z "$SHC" ]; then
    pass "session_handler_class empty (Redis sessions)"
    echo "session_handler_ok=yes"
else
    fail "session_handler_class = '$SHC' (should be empty)"
    echo "session_handler_ok=no"
fi

BEFORE=$(ssh ubuntu@"$SERVER_IP" "redis-cli DBSIZE 2>/dev/null || echo 0")
SESSIONS=$(ssh ubuntu@"$SERVER_IP" "redis-cli --scan --pattern 'PHPREDIS_SESSION:*' 2>/dev/null | head -3 | tr '\n' ' '" || true)
AFTER=$(ssh ubuntu@"$SERVER_IP" "redis-cli DBSIZE 2>/dev/null || echo 0")
echo "Redis keys: before=$BEFORE session_keys=$SESSIONS total=$AFTER"
if [ -n "$(echo "$SESSIONS" | tr -d ' ')" ]; then
    pass "Redis sessions active ($AFTER keys)"
    echo "redis_session_keys=$AFTER"
else
    ssh ubuntu@"$SERVER_IP" "curl -sk --resolve '$DOMAIN:443:127.0.0.1' -o /dev/null 'https://$DOMAIN/' 2>/dev/null || true"
    sleep 1
    AFTER2=$(ssh ubuntu@"$SERVER_IP" "redis-cli DBSIZE 2>/dev/null || echo 0")
    SESSIONS2=$(ssh ubuntu@"$SERVER_IP" "redis-cli --scan --pattern 'PHPREDIS_SESSION:*' 2>/dev/null | head -3 | tr '\n' ' '" || true)
    if [ -n "$(echo "$SESSIONS2" | tr -d ' ')" ]; then
        pass "Redis sessions active after curl ($AFTER2 keys)"
        echo "redis_session_keys=$AFTER2"
    else
        warn "Redis: no session keys (may need login first)"
        echo "redis_session_keys=0"
    fi
fi

# --- Promtail ---
PROMTAIL_POS=$(ssh ubuntu@"$SERVER_IP" "test -f /var/lib/promtail/positions.yml && echo yes || echo no" 2>/dev/null || echo "no")
if [ "$PROMTAIL_POS" = "yes" ]; then pass "Promtail positions: /var/lib/promtail/positions.yml"; else fail "Promtail positions file missing"; fi

PROMTAIL_ERRS=$(ssh ubuntu@"$SERVER_IP" "journalctl -u promtail --no-pager -n 50 2>/dev/null | grep -c 'error' || true")
if [ "${PROMTAIL_ERRS:-0}" -eq 0 ]; then pass "Promtail: 0 errors (last 50 lines)"; else warn "Promtail: ${PROMTAIL_ERRS} errors (last 50 lines)"; fi

PROMTAIL_PHP=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9080/metrics 2>/dev/null | grep -c 'promtail_read_bytes_total.*php.*fpm' || true")
if [ "${PROMTAIL_PHP:-0}" -gt 0 ]; then pass "Promtail: reading PHP-FPM log"; else fail "Promtail: NOT reading PHP-FPM log"; fi

PHP_LOG_PERMS=$(ssh ubuntu@"$SERVER_IP" "stat -c '%a %G' /var/log/php*-fpm.log 2>/dev/null || echo 'missing'")
if grep -q '640 adm' <<< "$PHP_LOG_PERMS"; then pass "PHP-FPM log: 640 adm"; else fail "PHP-FPM log perms: $PHP_LOG_PERMS"; fi

MANAGER_CODE=$(ssh ubuntu@"$SERVER_IP" "curl -sk --resolve '$DOMAIN:443:127.0.0.1' -o /dev/null -w '%{http_code}' 'https://$DOMAIN/manager/' 2>/dev/null || echo '000'")
if [ "$MANAGER_CODE" = "200" ]; then pass "MODX manager: HTTP 200"; else warn "MODX manager: HTTP $MANAGER_CODE"; fi
echo "modx_manager_code=$MANAGER_CODE"

RESP_TIME=$(ssh ubuntu@"$SERVER_IP" "curl -sk --resolve '$DOMAIN:443:127.0.0.1' -o /dev/null -w '%{time_total}' 'https://$DOMAIN/' 2>/dev/null || echo '0'" | tr ',' '.')
# time_total is seconds — report real ms (%.0f on seconds always showed 0ms and never tripped the 2s warn)
RESP_MS=$(awk -v t="$RESP_TIME" 'BEGIN { printf "%d", t * 1000 }' 2>/dev/null || echo 0)
echo "response_time_ms=$RESP_MS"
if [ "${RESP_MS:-999}" -lt 2000 ]; then pass "Response time: ${RESP_MS}ms"; else warn "Response time: ${RESP_MS}ms (slow)"; fi

MEM_TOTAL=$(ssh ubuntu@"$SERVER_IP" "free -m | awk 'NR==2 {print \$2}'" 2>/dev/null || echo "0")
MEM_USED=$(ssh ubuntu@"$SERVER_IP" "free -m | awk 'NR==2 {print \$3}'" 2>/dev/null || echo "0")
MEM_PCT=$(ssh ubuntu@"$SERVER_IP" "free -m | awk 'NR==2 {printf \"%.0f\", \$3/\$2*100}'" 2>/dev/null || echo "0")
echo "memory_usage=${MEM_USED}MB/${MEM_TOTAL}MB (${MEM_PCT}%)"
echo "memory_pct=$MEM_PCT"

PROJ_CLOUD=$(ssh ubuntu@"$SERVER_IP" "rclone lsf gdrive-crypt:DreamSeed/backups/project/ --max-depth 1 2>/dev/null | wc -l")
DB_CLOUD=$(ssh ubuntu@"$SERVER_IP" "rclone lsf gdrive-crypt:DreamSeed/backups/db/ --max-depth 1 2>/dev/null | wc -l")
echo "cloud_project=$PROJ_CLOUD"
echo "cloud_db=$DB_CLOUD"
echo "cloud_redis=$REDIS_CLOUD"

EXP_NODE=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9100/metrics 2>/dev/null | grep -c 'node_cpu' || echo 0")
EXP_MYSQL=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9104/metrics 2>/dev/null | grep -c 'mysql_up' || echo 0")
EXP_REDIS=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9121/metrics 2>/dev/null | grep -c 'redis_up' || echo 0")
EXP_NGINX=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:9113/metrics 2>/dev/null | grep -c 'nginx_connections_active' || curl -sf http://127.0.0.1:9117/metrics 2>/dev/null | grep -c 'apache_up' || echo 0")
EXP_VM=$(ssh ubuntu@"$SERVER_IP" "curl -sf http://127.0.0.1:8428/health 2>/dev/null | grep -c 'OK' || echo 0")
echo "exporter_node=$EXP_NODE"
echo "exporter_mysql=$EXP_MYSQL"
echo "exporter_redis=$EXP_REDIS"
echo "exporter_web=$EXP_NGINX"
echo "exporter_vm=$EXP_VM"

CRON_COUNT=$(ssh ubuntu@"$SERVER_IP" "crontab -l 2>/dev/null | grep -v '^#' | grep -v '^$' | wc -l" || echo 0)
echo "cron_jobs=$CRON_COUNT"
if [ "${CRON_COUNT:-0}" -ge 5 ]; then pass "Cron jobs: $CRON_COUNT"; else warn "Cron jobs: ${CRON_COUNT:-0} (expected 5+)"; fi

GRAFANA_LOGIN=$(ssh ubuntu@"$SERVER_IP" 'PW=$(sudo grep -oP "(?<=GF_SECURITY_ADMIN_PASSWORD=).*" /etc/grafana/grafana.env 2>/dev/null || true); if [ -z "$PW" ]; then echo "no-env"; exit 0; fi; F=$(mktemp); chmod 600 "$F"; printf "machine 127.0.0.1\nlogin admin\npassword %s\n" "$PW" > "$F"; R=$(curl -s -o /dev/null -w "%{http_code}" --netrc-file "$F" http://127.0.0.1:3000/api/user 2>/dev/null || echo "000"); rm -f "$F"; echo "$R"' 2>/dev/null || echo "000")
if [ "${GRAFANA_LOGIN:-000}" = "200" ]; then pass "Grafana admin login OK (HTTP 200)"; else warn "Grafana admin login: HTTP ${GRAFANA_LOGIN:-000}"; fi

# ==== Checks end ====
echo "test_summary=P:${P} F:${F} W:${W}"
echo "test_fails=${FAIL_ITEMS:-none}"
[ "$F" -eq 0 ]
