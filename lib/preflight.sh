# Preflight checks for deploy.sh
# shellcheck shell=bash
# Sourced by deploy.sh — do not execute directly.

# Guard against shipping protected-ref (main/master) code to dev envs. A real
# incident pushed prod-main to dev-aws via workflow_dispatch. Dev must run from
# dev/feature branches; prod is unaffected. ALLOW_UNPROTECTED_REF=1 overrides.
guard_source_ref() {
    local refs residue
    refs="${GIT_REF:-}"
    if [[ -z "$refs" ]]; then
        refs="$(git -C "${SCRIPT_DIR:-.}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
    fi
    residue="$(basename "${refs//refs\/heads\//}")"
    [[ "$TARGET" =~ ^dev- && "$DESTROY_MODE" == "false" ]] || return 0
    case "$residue" in
        main | master)
            if [[ -n "${ALLOW_UNPROTECTED_REF:-}" ]]; then
                echo "⚠ Warning: dev env deploying from protected ref '$residue' (allowed via ALLOW_UNPROTECTED_REF)"
            else
                echo "✗ Error: TARGET=$TARGET (dev) cannot deploy from ref '$refs' (main/master)."
                echo "  Dev envs run from the dev branch; this blocks a prod ref from leaking into dev."
                echo "  To force anyway (not recommended): ALLOW_UNPROTECTED_REF=1 ./deploy.sh ..."
                exit 1
            fi
            ;;
    esac
}

check_prerequisites() {
    local missing=()
    [[ "$DESTROY_MODE" == "false" ]] && {
        command -v "$ANSIBLE_PLAYBOOK" &>/dev/null || missing+=("ansible-playbook")
        command -v ansible-vault &>/dev/null || missing+=("ansible-vault")
    }
    # Terraform is only required when it will actually run. `--offline` / `-i`
    # deploys are Ansible-only and must survive a Terraform CLI or TFC outage.
    # Destroy always needs it (it drives `terraform destroy`).
    if [[ "$SKIP_TERRAFORM" == "false" || "$DESTROY_MODE" == "true" ]]; then
        command -v "$TERRAFORM" &>/dev/null || missing+=("terraform")
    fi
    command -v ssh &>/dev/null || missing+=("ssh")
    command -v ssh-keygen &>/dev/null || missing+=("ssh-keygen")
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "Missing: ${missing[*]}"
        exit 1
    fi
}

# --offline: pick the server IP from live sources rather than trusting the
# local cache alone. Precedence: explicit -i (already set) > Hetzner API >
# Cloudflare origin A record > last successful deploy. A stale cache is
# corrected and reported instead of sending Ansible to the wrong box.
resolve_offline_ip() {
    [[ "${OFFLINE_MODE:-false}" == "true" ]] || return 0
    [[ -z "$EXISTING_IP" ]] || return 0

    local api="" dns="" cached="" chosen="" candidate
    if [[ "$TF_PROVIDER" == "hetzner" ]]; then
        api=$(hcloud_server_ip "${HETZNER_SERVER_NAME:-dreamseed-$TARGET}" 2>/dev/null || true)
    fi
    dns=$(cf_a_record_ip "$DEPLOY_DOMAIN" 2>/dev/null || true)
    cached=$(read_target_ip "$TARGET" 2>/dev/null || true)

    for candidate in "$api" "$dns" "$cached"; do
        if [[ -n "$candidate" ]]; then
            chosen="$candidate"
            break
        fi
    done
    if [[ -z "$chosen" ]]; then
        echo "Error: --offline could not determine an IP for '$TARGET'."
        echo "  Tried: Hetzner API, Cloudflare A record ($DEPLOY_DOMAIN), local cache."
        echo "  Pass -i <IP> explicitly."
        exit 1
    fi
    if [[ -n "$cached" && "$cached" != "$chosen" ]]; then
        echo "  ⚠ Offline cache is stale ($cached), live IP is $chosen — using $chosen"
    fi
    EXISTING_IP="$chosen"
    save_target_ip "$chosen" "$DEPLOY_DOMAIN"
    echo "  ⚠ Offline mode: using last known IP $EXISTING_IP for $TARGET (Terraform skipped)"
    echo "    LAST RESORT — owner approval required; state is not refreshed or verified."
}

preflight_checks() {
    guard_source_ref
    check_prerequisites

    resolve_env_file "$ENV_FILE"
    local env_src="$ENV_SRC"
    parse_env_file "$env_src" || exit 1
    export DB_PASS PHP_VERSION CLOUDFLARE_API_TOKEN CLOUDFLARE_FIREWALL_TOKEN GRAFANA_PASS DEPLOY_DOMAIN WEB_SERVER
    export SSH_PUBLIC_KEY_PATH ADDITIONAL_SSH_KEYS
    export BETTERUPTIME_API_TOKEN BETTERUPTIME_BACKUP_KEY BETTERUPTIME_GDRIVE_KEY BETTERUPTIME_REPORT_DAILY_KEY BETTERUPTIME_REPORT_WEEKLY_KEY BETTERUPTIME_VERIFY_KEY BETTERUPTIME_CHECK_SERVICES_KEY
    export GOOGLE_ADS_CLIENT_ID GOOGLE_ADS_CLIENT_SECRET GOOGLE_ADS_REFRESH_TOKEN GOOGLE_ADS_DEVELOPER_TOKEN GOOGLE_ADS_CUSTOMER_ID GOOGLE_ADS_LOGIN_CUSTOMER_ID
    export TG_TOKEN TG_CHAT_ID TG_THREAD_ID
    export OWNER LOKI_URL LOKI_USERNAME FARO_COLLECTOR_URL FARO_APP_NAME
    export RCLONE_CRYPT_PASSWORD
    export UBUNTU_PRO_TOKEN

    # Resolve CF zone ID from the target domain — for fail2ban edge-ban action.
    # Skip if token unset (web jails fall back to log-only).
    if [[ -n "${CLOUDFLARE_API_TOKEN:-}" && -n "${CLOUDFLARE_FIREWALL_TOKEN:-}" ]]; then
        CLOUDFLARE_ZONE_ID=$(_cf_zone_id "$DEPLOY_DOMAIN" 2>/dev/null || true)
        if [[ -z "$CLOUDFLARE_ZONE_ID" ]]; then
            echo "  ⚠ Warning: could not resolve Cloudflare zone for $DEPLOY_DOMAIN — fail2ban web bans will be log-only"
        fi
        export CLOUDFLARE_ZONE_ID
    fi

    # Prod: full setup only when keys are missing; otherwise reconcile heartbeat
    # period/grace every deploy so drift can't silently weaken the dead-man switch.
    # Never in check/dry-run: those modes must not mutate anything.
    if [[ "$TARGET" =~ ^prod && -n "${BETTERUPTIME_API_TOKEN:-}" &&
        "$DESTROY_MODE" == "false" && "$CHECK_MODE" == "false" && "$DRY_RUN" == "false" ]]; then
        if [[ -z "${BETTERUPTIME_BACKUP_KEY:-}" ]]; then
            if bash "$SCRIPT_DIR/scripts/setup_betteruptime.sh" --write-env; then
                resolve_env_file "$ENV_FILE"
                env_src="$ENV_SRC"
                parse_env_file "$env_src" || exit 1
            else
                echo "⚠ Warning: Better Stack heartbeat setup failed. Continuing without heartbeats."
                echo "  To set up manually later, run: bash scripts/setup_betteruptime.sh --write-env"
            fi
        else
            bash "$SCRIPT_DIR/scripts/setup_betteruptime.sh" --heartbeats-only ||
                echo "⚠ Warning: Better Stack heartbeat reconcile failed. Continuing."
        fi
    fi

    apply_target_vars

    # Resolve --offline IPs only after target tokens are loaded (Hetzner API /
    # Cloudflare). No-op unless --offline was requested.
    resolve_offline_ip

    # DNS token is mandatory for a real deploy — update_cloudflare_dns would
    # otherwise skip silently and report success with a stale record.
    if [[ "$DESTROY_MODE" == "false" && "$CHECK_MODE" == "false" &&
        "$DRY_RUN" == "false" && "${SKIP_DNS:-false}" == "false" &&
        -z "${CLOUDFLARE_API_TOKEN:-}" ]]; then
        echo "Error: CLOUDFLARE_API_TOKEN not set — DNS would not update (use --no-dns to skip intentionally)"
        exit 1
    fi

    # Load Grafana Cloud credentials (PROD_ for prod, DEV_ for all dev)
    local gc_pfx="DEV"
    [[ "$TARGET" =~ ^prod ]] && gc_pfx="PROD"
    local gc_url="${gc_pfx}_GRAFANA_CLOUD_URL"
    local gc_user="${gc_pfx}_GRAFANA_CLOUD_USERNAME"
    local gc_token="${gc_pfx}_GRAFANA_CLOUD_TOKEN"
    GRAFANA_CLOUD_URL="${!gc_url:-}"
    GRAFANA_CLOUD_USERNAME="${!gc_user:-}"
    GRAFANA_CLOUD_TOKEN="${!gc_token:-}"
    export GRAFANA_CLOUD_URL GRAFANA_CLOUD_USERNAME GRAFANA_CLOUD_TOKEN

    # Loki tenant is per-stack (dev=vitalikuts logs-prod-025/1630695,
    # prod=dreamseed logs-prod-036/1630689): on prod targets prefer the
    # PROD_LOKI_* overrides so promtail doesn't ship prod logs into dev's tenant.
    if [[ "$TARGET" =~ ^prod && -n "${PROD_LOKI_URL:-}" ]]; then
        LOKI_URL="$PROD_LOKI_URL"
        [[ -n "${PROD_LOKI_USERNAME:-}" ]] && LOKI_USERNAME="$PROD_LOKI_USERNAME"
        export LOKI_URL LOKI_USERNAME
    fi

    # Faro app is per-domain, but the collector URL is per-Grafana-Cloud-stack
    # (same split as Loki above): on prod targets prefer PROD_FARO_COLLECTOR_URL.
    if [[ "$TARGET" =~ ^prod && -n "${PROD_FARO_COLLECTOR_URL:-}" ]]; then
        FARO_COLLECTOR_URL="$PROD_FARO_COLLECTOR_URL"
        export FARO_COLLECTOR_URL
    fi

    # Sanity checks — remote_write to Grafana Cloud has 3 easy ways to fail silently.
    # Cheap format hints so a bad value doesn't ship a 401-loop to the server.
    if [[ -n "$GRAFANA_CLOUD_URL" ]]; then
        if [[ "$GRAFANA_CLOUD_URL" != *"prometheus-"* ]]; then
            echo "⚠ Warning: ${gc_url}=${GRAFANA_CLOUD_URL}"
            echo "  Expected regional Prometheus URL (https://prometheus-prod-NN-<region>.grafana.net)."
            echo "  Vanity URL <stack>.grafana.net does NOT accept remote_write — will 401."
        fi
        if [[ "$GRAFANA_CLOUD_URL" == */api/prom/push ]]; then
            echo "⚠ Warning: ${gc_url} ends with /api/prom/push — template will append it again."
            echo "  Strip the suffix; the vmagent role adds it."
        fi
    fi
    if [[ -n "$GRAFANA_CLOUD_TOKEN" && "$GRAFANA_CLOUD_TOKEN" == glsa_* ]]; then
        echo "✗ Error: ${gc_token} starts with glsa_ (Service Account token)."
        echo "  vmagent needs a Cloud Access Policy token (glc_*, scope=metrics:write)."
        echo "  glsa_* tokens are for Terraform provider — belongs in ${gc_pfx}_GRAFANA_CLOUD_SA_TOKEN."
        exit 1
    fi

    SSH_KEY="${SSH_PRIVATE_KEY_PATH:-}"
    SSH_KEY="${SSH_KEY/#\~/$HOME}"
    if [[ -z "$SSH_KEY" ]]; then
        echo "Error: SSH_PRIVATE_KEY_PATH not set"
        exit 1
    fi
    if [[ ! -f "$SSH_KEY" ]]; then
        echo "Error: SSH key not found: $SSH_KEY"
        exit 1
    fi

    if [[ "$DESTROY_MODE" == "false" && "$CHECK_MODE" == "false" && "$DRY_RUN" == "false" ]]; then
        if [[ -z "${DB_PASS:-}" ]]; then
            echo "Error: DB_PASS not set"
            exit 1
        fi
        if [[ -z "${GRAFANA_PASS:-}" ]]; then
            echo "Error: GRAFANA_PASS not set"
            exit 1
        fi
    fi

    if [[ "$TF_PROVIDER" == "aws" ]]; then
        if [[ -z "${AWS_ACCESS_KEY:-}" || -z "${AWS_SECRET_KEY:-}" ]]; then
            echo "Error: AWS credentials required"
            exit 1
        fi
        : "${AWS_REGION:=us-west-1}"
        if [[ -z "${SSH_PUBLIC_KEY_PATH:-}" ]]; then
            echo "Error: SSH_PUBLIC_KEY_PATH not set"
            exit 1
        fi
    fi

    if [[ "$TF_PROVIDER" == "hetzner" && -z "${HCLOUD_TOKEN:-}" ]]; then
        echo "Error: HCLOUD_TOKEN not set"
        exit 1
    fi
    if [[ "$SKIP_TERRAFORM" == "false" && ! -f "$TF_DIR/main.tf" ]]; then
        echo "Error: $TF_DIR/main.tf not found"
        exit 1
    fi
}
