# Shared helper functions for deploy.sh
# Sourced by deploy.sh — do not execute directly.
# shellcheck shell=bash

format_time() {
    local s=$1
    if [[ $s -ge 3600 ]]; then
        printf "%dh %02dm %02ds" $((s / 3600)) $(((s % 3600) / 60)) $((s % 60))
    elif [[ $s -ge 60 ]]; then
        printf "%dm %02ds" $((s / 60)) $((s % 60))
    else printf "%ds" "$s"; fi
}

log() { echo "[$(date '+%H:%M:%S')] $*" >>"$LOG"; }

step_start() {
    STEP_START=$(date +%s)
    STEP_LABEL="$*"
    log "▶ $*"
    if [[ "$TTY" == "true" ]]; then
        printf "\n  \033[1m▶ %s\033[0m\n" "$*"
    else
        printf "\n  ▶ %s\n" "$*"
    fi
}

step_ok() {
    local d=$(($(date +%s) - STEP_START))
    STEP_NAMES+=("$STEP_LABEL")
    STEP_TIMES+=("$d")
    log "✓ $STEP_LABEL (elapsed: $(format_time $d))"
    if [[ "$TTY" == "true" ]]; then
        printf "  ${GREEN}✓${NC} %s (${YELLOW}%s${NC})\n" "$STEP_LABEL" "$(format_time $d)"
    else
        printf "  ✓ %s (%s)\n" "$STEP_LABEL" "$(format_time $d)"
    fi
}

step_fail() {
    log "✗ $*"
    if [[ "$TTY" == "true" ]]; then
        printf "\n  ${RED}✗${NC} %s\n" "$*"
    else
        printf "\n  ✗ %s\n" "$*"
        echo "::error title=${STEP_LABEL:-Deploy}::$1"
    fi
    write_deploy_history "FAILURE" "$*"
    exit 1
}

cleanup() {
    if [[ -n "${DEPLOY_VARS_TMP:-}" && -d "${DEPLOY_VARS_TMP:-}" ]]; then
        if command -v shred &>/dev/null; then
            find "$DEPLOY_VARS_TMP" -type f -exec shred -u {} + 2>/dev/null || true
        fi
        rm -rf "$DEPLOY_VARS_TMP"
    fi
    if [[ -n "${ENV_DECRYPTED_TMP:-}" && -f "${ENV_DECRYPTED_TMP:-}" ]]; then
        if command -v shred &>/dev/null; then
            shred -u "$ENV_DECRYPTED_TMP" 2>/dev/null || true
        else
            rm -f "$ENV_DECRYPTED_TMP"
        fi
    fi
    [[ -n "${TF_TMP_OUT:-}" && -f "${TF_TMP_OUT:-}" ]] && rm -f "$TF_TMP_OUT" || true
    [[ -n "${TF_STATE_BACKUP_TMP:-}" && -f "${TF_STATE_BACKUP_TMP:-}" ]] && rm -f "$TF_STATE_BACKUP_TMP" || true
    # Defense in depth: a deploy aborted between `state pull` and a successful
    # vault encrypt must never leave plaintext tfstate (user_data, keys, IPs).
    if [[ -n "${TF_STATE_PLAINTEXT:-}" && -f "${TF_STATE_PLAINTEXT:-}" ]]; then
        if command -v shred &>/dev/null; then
            shred -u "$TF_STATE_PLAINTEXT" 2>/dev/null || rm -f "$TF_STATE_PLAINTEXT" 2>/dev/null || true
        else
            rm -f "$TF_STATE_PLAINTEXT" 2>/dev/null || true
        fi
    fi
}

write_deploy_history() {
    local status="$1" msg="${2:-}" ts dur
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    dur=$(($(date +%s) - DEPLOY_START))
    printf "%s | %-7s | %-8s | %-6s | %-15s | %5ss | v%s" \
        "$ts" "$status" "$TARGET" "${WEB_SERVER:-N/A}" "${SERVER_IP:-N/A}" "$dur" "$VERSION" >>"$DEPLOY_HISTORY"
    [[ -n "$msg" ]] && printf " | %s" "$msg" >>"$DEPLOY_HISTORY"
    echo >>"$DEPLOY_HISTORY"
}

rotate_logs() {
    local max="${MAX_LOG_FILES:-10}" f
    ((max < 1)) && max=1
    while IFS= read -r f; do rm -f "$f"; done < <(ls -1t "$LOG_DIR"/deploy_2*.log 2>/dev/null | tail -n +$((max + 1))) 2>/dev/null || true
    while IFS= read -r f; do rm -f "$f"; done < <(ls -1t "$LOG_DIR"/terraform_2*.log 2>/dev/null | tail -n +$((max + 1))) 2>/dev/null || true
    # Rotate deploy_history.log with timestamp (keep last 10 archives)
    if [[ -f "$LOG_DIR/deploy_history.log" && $(wc -l <"$LOG_DIR/deploy_history.log") -gt 500 ]]; then
        mv "$LOG_DIR/deploy_history.log" "$LOG_DIR/deploy_history_$(date +%s).log" 2>/dev/null || true
        while IFS= read -r f; do rm -f "$f"; done < <(ls -1t "$LOG_DIR"/deploy_history_*.log 2>/dev/null | tail -n +$((max + 1))) 2>/dev/null || true
    fi
}

# --- Terraform-free fallback: last known server IP per target -------------
# Written after every successful deploy. Lets `deploy.sh --offline` rerun
# Ansible on the existing box while Terraform/Terraform Cloud is unavailable.
# Plain TSV (no jq): TARGET<TAB>IP<TAB>DOMAIN<TAB>UTC timestamp.
save_target_ip() {
    local ip="$1" domain="${2:-}"
    [[ -n "$ip" && -n "${TARGET:-}" && -n "${LAST_IP_CACHE:-}" ]] || return 0
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 0
    mkdir -p "$(dirname "$LAST_IP_CACHE")" 2>/dev/null || return 0    # non-fatal: a read-only checkout must not fail a deploy
    local tmp
    tmp=$(mktemp "${TMPDIR:-/tmp}/last_ips.XXXXXX") || return 0
    if [[ -f "$LAST_IP_CACHE" ]]; then
        awk -F'\t' -v t="$TARGET" '$1 != t' "$LAST_IP_CACHE" >>"$tmp" 2>/dev/null || true
    fi
    printf '%s\t%s\t%s\t%s\n' "$TARGET" "$ip" "$domain" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$tmp"
    chmod 600 "$tmp" 2>/dev/null || true
    mv "$tmp" "$LAST_IP_CACHE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
}

read_target_ip() {
    local target="${1:-${TARGET:-}}"
    [[ -n "$target" && -f "${LAST_IP_CACHE:-}" ]] || return 1
    local ip
    ip=$(awk -F'\t' -v t="$target" '$1 == t { found = $2 } END { if (found) print found }' \
        "$LAST_IP_CACHE" 2>/dev/null)
    [[ -n "$ip" ]] || return 1
    printf '%s\n' "$ip"
}

# Origin IPv4 from the Cloudflare A record. Works for proxied (orange-cloud)
# records too — the API exposes the origin content even though DNS answers with
# edge IPs. Used by --offline to detect a stale local IP cache.
cf_a_record_ip() {
    local domain="$1"
    [[ -n "${CLOUDFLARE_API_TOKEN:-}" ]] || return 1
    local zone_id
    zone_id=$(_cf_zone_id "$domain") || return 1
    _cfcurl --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
        "https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records?type=A&name=$domain" \
        | jq -r '(.result[0].content // empty)' 2>/dev/null
}

# Authoritative Hetzner server IPv4 by name (dreamseed-<environment>).
# Source of truth when both the DNS record and the local cache are stale,
# e.g. the box was re-provisioned but a later Ansible phase failed.
hcloud_server_ip() {
    local name="$1"
    [[ -n "${HCLOUD_TOKEN:-}" && -n "$name" ]] || return 1
    _cfcurl --config <(_bearer_auth "$HCLOUD_TOKEN") \
        "https://api.hetzner.cloud/v1/servers?name=$name" \
        | jq -r '(.servers[0].public_net.ipv4.ip // empty)' 2>/dev/null
}

# -f: HTTP errors must be failures, not empty-but-successful responses
# (an empty 4xx body used to look like "no record exists").
_cfcurl() { curl -fsS --connect-timeout 5 --max-time 15 "$@"; }

# Auth header via process substitution (not argv) — token stays out of ps aux.
# Usage: curl ... --config <(_bearer_auth "$TOKEN") ...
_bearer_auth() { printf 'header = "Authorization: Bearer %s"\n' "$1"; }

# Resolve Cloudflare zone ID from any (sub)domain by walking labels up to the
# registrable zone (e.g. ssh.aws.vitalikuts.online → vitalikuts.online). Works
# for arbitrary nesting; apex domains resolve on the first attempt.
_cf_zone_id() {
    local domain="$1"
    [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]] && {
        log "Cloudflare: CLOUDFLARE_API_TOKEN not set"
        return 1
    }
    local api_base="https://api.cloudflare.com/client/v4"
    local candidate="$domain"
    local zone_id=""
    while [[ "$candidate" == *.* ]]; do
        zone_id=$(_cfcurl --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
            "$api_base/zones?name=$candidate" | jq -r '.result[0].id // ""' 2>/dev/null) || zone_id=""
        [[ -n "$zone_id" ]] && {
            echo "$zone_id"
            return 0
        }
        candidate="${candidate#*.}"
    done
    log "Cloudflare: no zone found for $domain"
    return 1
}

update_cloudflare_dns() {
    local domain="$1" ip="$2"
    [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]] && {
        log "Cloudflare DNS: skip (token not set)"
        return 0
    }
    local api_base="https://api.cloudflare.com/client/v4"
    local zone_id
    zone_id=$(_cf_zone_id "$domain") || return 1
    local base="$api_base/zones/$zone_id/dns_records"
    local type="A"

    local existing
    existing=$(_cfcurl --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
        "$base?type=$type&name=$domain") || {
        # A network/API error must NOT look like "no record": that used to
        # create a duplicate A record which later runs never reconciled.
        log "Cloudflare DNS: API request failed for $domain"
        echo "  ✗ Cloudflare DNS: API request failed (network/permissions)" >&2
        return 1
    }

    local count old_ips rid
    local -a record_ids=()
    count=$(jq -r '.result | length' <<<"$existing" 2>/dev/null) || {
        log "Cloudflare DNS: invalid API response for $domain"
        echo "  ✗ Cloudflare DNS: invalid API response" >&2
        return 1
    }
    # No mapfile: deploy.sh may run on macOS bash 3.2.
    while IFS= read -r rid; do record_ids+=("$rid"); done < <(jq -r '.result[].id' <<<"$existing")
    old_ips=$(jq -r '[.result[].content] | unique | join(",")' <<<"$existing")

    local ttl="${CLOUDFLARE_DNS_TTL:-120}"
    local dns_body
    # Build JSON via jq (not printf) — escapes special chars in domain/ip and
    # validates ttl as a number (errors out if non-numeric, preventing injection).
    dns_body=$(jq -nc --arg type "$type" --arg name "$domain" --arg content "$ip" \
        --argjson ttl "$ttl" --argjson proxied true \
        '{type:$type,name:$name,content:$content,ttl:$ttl,proxied:$proxied}') || {
        log "Cloudflare DNS: invalid ttl '$ttl' (must be a number)"
        echo "  ✗ Cloudflare DNS: invalid ttl '$ttl' (must be a number)" >&2
        return 1
    }

    if [[ "$count" -gt 0 ]]; then
        [[ "$old_ips" == "$ip" ]] && {
            log "Cloudflare DNS: $domain → $ip (unchanged)"
            return 0
        }
        [[ "$count" -gt 1 ]] && {
            log "Cloudflare DNS: $count A records for $domain — reconciling all to $ip"
            echo "  ⚠ Cloudflare DNS: $count A records for $domain — updating all to $ip"
        }
        local id
        for id in "${record_ids[@]}"; do
            if ! _cfcurl --retry 1 --retry-delay 3 -X PUT "$base/$id" \
                --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
                -H "Content-Type: application/json" \
                -d "$dns_body" | jq -e '.success' >/dev/null 2>&1; then
                log "Cloudflare DNS: UPDATE FAILED for $domain (record $id)"
                echo "  ✗ Cloudflare DNS: update failed (check token/permissions)" >&2
                return 1
            fi
        done
        log "Cloudflare DNS: $domain $old_ips → $ip"
        echo "  ✓ Cloudflare DNS: $domain → $ip"
        return 0
    else
        if _cfcurl --retry 1 --retry-delay 3 -X POST "$base" \
            --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
            -H "Content-Type: application/json" \
            -d "$dns_body" | jq -e '.success' >/dev/null 2>&1; then
            log "Cloudflare DNS: $domain → $ip (created)"
            echo "  ✓ Cloudflare DNS: $domain → $ip"
            return 0
        else
            log "Cloudflare DNS: CREATE FAILED for $domain"
            echo "  ✗ Cloudflare DNS: create failed (check token/permissions)"
            return 1
        fi
    fi
}

delete_cloudflare_dns() {
    local domain="$1"
    [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]] && {
        log "Cloudflare DNS cleanup: skip (token not set)"
        echo "  — Cloudflare DNS: skipped (token not set)"
        return 0
    }
    local api_base="https://api.cloudflare.com/client/v4"
    local zone_id
    zone_id=$(_cf_zone_id "$domain") || return 0
    local base="$api_base/zones/$zone_id/dns_records"

    local existing
    existing=$(_cfcurl --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
        "$base?type=A&name=$domain") || {
        log "Cloudflare DNS cleanup: API request failed for $domain"
        echo "  ⚠ Cloudflare DNS: cleanup request failed" >&2
        return 1
    }

    local -a record_ids=()
    local rid
    while IFS= read -r rid; do record_ids+=("$rid"); done < <(jq -r '.result[].id' <<<"$existing" 2>/dev/null)

    [[ ${#record_ids[@]} -eq 0 ]] && {
        log "Cloudflare DNS cleanup: no A record found for $domain"
        echo "  — Cloudflare DNS: no A record found"
        return 0
    }

    local id ok=1
    for id in "${record_ids[@]}"; do
        _cfcurl --retry 1 --retry-delay 3 -X DELETE "$base/$id" \
            --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
            -H "Content-Type: application/json" | jq -e '.success' >/dev/null 2>&1 || ok=0
    done
    if [[ "$ok" -eq 1 ]]; then
        log "Cloudflare DNS: deleted ${#record_ids[@]} A record(s) for $domain"
        echo "  ✓ Cloudflare DNS: deleted $domain"
    else
        log "Cloudflare DNS: DELETE FAILED for $domain"
        echo "  ✗ Cloudflare DNS: delete failed (check token/permissions)"
        return 1
    fi
}

# Update Cloudflare DNS A record WITHOUT proxy (grey cloud) — for SSH access
update_cloudflare_dns_direct() {
    local subdomain="$1" ip="$2"
    [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]] && {
        log "Cloudflare direct DNS: skip (token not set)"
        return 0
    }
    local zone_id
    zone_id=$(_cf_zone_id "$subdomain") || return 1
    local base="https://api.cloudflare.com/client/v4/zones/$zone_id/dns_records"
    local ttl="${CLOUDFLARE_DNS_TTL:-120}"

    local existing
    existing=$(_cfcurl --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") "$base?type=A&name=$subdomain") || {
        log "Cloudflare direct DNS: API request failed for $subdomain"
        echo "  ⚠ SSH DNS: request failed" >&2
        return 1
    }

    local count old_ip rid
    local -a record_ids=()
    count=$(jq -r '.result | length' <<<"$existing" 2>/dev/null) || {
        log "Cloudflare direct DNS: invalid API response for $subdomain"
        echo "  ⚠ SSH DNS: invalid API response" >&2
        return 1
    }
    while IFS= read -r rid; do record_ids+=("$rid"); done < <(jq -r '.result[].id' <<<"$existing")
    old_ip=$(jq -r '.result[0].content // ""' <<<"$existing")

    local dns_body
    # Build JSON via jq (not printf) — escapes special chars in subdomain/ip and
    # validates ttl as a number (errors out if non-numeric, preventing injection).
    dns_body=$(jq -nc --arg name "$subdomain" --arg content "$ip" \
        --argjson ttl "$ttl" --argjson proxied false \
        '{type:"A",name:$name,content:$content,ttl:$ttl,proxied:$proxied}') || {
        log "Cloudflare direct DNS: invalid ttl '$ttl' (must be a number)"
        echo "  ⚠ SSH DNS: invalid ttl '$ttl' (must be a number)" >&2
        return 1
    }

    if [[ "$count" -gt 0 ]]; then
        [[ "$old_ip" == "$ip" ]] && {
            log "Cloudflare direct DNS: $subdomain → $ip (unchanged)"
            return 0
        }
        if _cfcurl --retry 1 --retry-delay 3 -X PUT "$base/${record_ids[0]}" \
            --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
            -H "Content-Type: application/json" \
            -d "$dns_body" >/dev/null 2>&1; then
            log "Cloudflare direct DNS: $subdomain → $ip"
            echo "  ✓ SSH DNS: $subdomain → $ip"
            return 0
        else
            log "Cloudflare direct DNS: UPDATE FAILED for $subdomain"
            echo "  ⚠ SSH DNS: update failed (check token/permissions)"
            return 1
        fi
    else
        if _cfcurl --retry 1 --retry-delay 3 -X POST "$base" \
            --config <(_bearer_auth "$CLOUDFLARE_API_TOKEN") \
            -H "Content-Type: application/json" \
            -d "$dns_body" >/dev/null 2>&1; then
            log "Cloudflare direct DNS: $subdomain → $ip (created)"
            echo "  ✓ SSH DNS: $subdomain → $ip"
            return 0
        else
            log "Cloudflare direct DNS: CREATE FAILED for $subdomain"
            echo "  ⚠ SSH DNS: $subdomain create failed (check token/permissions)"
            return 1
        fi
    fi
}

print_summary() {
    echo ""
    echo "  ──────────────────────────────────────────────────────"
    printf "  %-5s %-35s %s\n" "" "Step" "Time"
    echo "  ──────────────────────────────────────────────────────"
    local i
    for i in "${!STEP_NAMES[@]}"; do
        printf "  %-40s ${YELLOW}%s${NC}\n" "${STEP_NAMES[$i]}" "$(format_time "${STEP_TIMES[$i]}")"
    done
    echo "  ──────────────────────────────────────────────────────"
    local total=$(($(date +%s) - DEPLOY_START))
    printf "  %-40s ${YELLOW}%s${NC}\n" "Total" "$(format_time $total)"
}
