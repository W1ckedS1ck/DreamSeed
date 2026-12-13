# CLI argument parsing and target resolution for deploy.sh
# shellcheck shell=bash
# shellcheck disable=SC2034  # globals (EXISTING_IP, PARALLEL_MODE, ...) are read by deploy.sh and lib/stages.sh
# Sourced by deploy.sh — do not execute directly.

usage() {
    cat <<'EOF'
DreamSeed Deploy Script  v2.0.0

Usage: deploy.sh TARGET -n|-a [OPTIONS]

TARGETS:
  prod               AWS        dreamseed.online
  dev-aws            AWS        aws.vitalikuts.online
  dev-hetz           Hetzner    hetz.vitalikuts.online
  prod-hetz          Hetzner    dreamseed.online
  test               Hetzner    test.vitalikuts.online (ephemeral — restore-test only)

WEB SERVER (required):
  -n                 Nginx
  -a                 Apache

OPTIONS:
  -i IP              Skip Terraform, use existing server
  --offline          Skip Terraform, reuse the last known IP for TARGET.
                     OWNER-APPROVED LAST RESORT ONLY (Terraform Cloud outage)
  -x, --destroy      Destroy resources
  -p, --parallel     Parallel playbook execution (4 phases)
  -d, --dry-run      Preview only
  -c, --check        Validate config & syntax only (no deploy)
  --no-dns           Skip Cloudflare DNS update
  -h                 Show this help
   --logs [tf]        Tail latest deploy/terraform log
   --lint             Run all linters locally (no deploy)
EOF
}

parse_args() {
    [[ $# -eq 0 ]] && {
        usage
        exit 1
    }

    if [[ "$1" == "--logs" ]]; then
        local prefix="deploy"
        [[ "${2:-}" == "tf" || "${2:-}" == "terraform" ]] && prefix="terraform"
        local latest
        # nullglob prevents a literal "deploy_*.log" pattern being passed to
        # ls (which would fail and trip set -e before the "No logs" branch).
        shopt -s nullglob
        local logs=("$LOG_DIR/${prefix}_"*.log)
        shopt -u nullglob
        [[ ${#logs[@]} -eq 0 ]] && {
            echo "No ${prefix} logs found"
            exit 1
        }
        latest=$(ls -t "${logs[@]}" | head -1)
        tail -f "$latest"
        exit 0
    fi

    if [[ "$1" == "--lint" ]]; then
        run_lint && exit 0
        echo "  ✗ Some linters reported issues (see above)"
        exit 1
    fi

    while [[ $# -gt 0 ]]; do
        case $1 in
            prod | dev-aws | dev-hetz | prod-hetz | test)
                TARGET="$1"
                shift
                ;;
            -n)
                WEB_SERVER="nginx"
                shift
                ;;
            -a)
                WEB_SERVER="apache"
                shift
                ;;
            -i | --ip)
                if [[ -z "${2:-}" || "$2" =~ ^- ]]; then
                    echo "Error: -i requires an IP address argument"
                    usage
                    exit 1
                fi
                EXISTING_IP="$2"
                SKIP_TERRAFORM=true
                shift 2
                ;;
            --offline)
                OFFLINE_MODE=true
                SKIP_TERRAFORM=true
                shift
                ;;
            -x | --destroy)
                DESTROY_MODE=true
                shift
                ;;
            -p | --parallel)
                PARALLEL_MODE=true
                shift
                ;;
            -d | --dry-run)
                DRY_RUN=true
                shift
                ;;
            -c | --check)
                CHECK_MODE=true
                shift
                ;;
            --no-dns)
                SKIP_DNS=true
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            *)
                echo "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    if [[ -z "$TARGET" ]]; then
        echo "Error: target required"
        usage
        exit 1
    fi
    if [[ -z "$WEB_SERVER" && "$DESTROY_MODE" == "false" ]]; then
        echo "Error: web server required (-n/-a)"
        usage
        exit 1
    fi
    if [[ "${OFFLINE_MODE:-false}" == "true" && "$DESTROY_MODE" == "true" ]]; then
        echo "Error: --offline cannot be combined with --destroy (destroy needs Terraform state)"
        exit 1
    fi
}

resolve_target() {
    ENV_FILE="$SCRIPT_DIR/secrets/.env"
    case "$TARGET" in
        # NOTE: prod (AWS) is dormant — the live dreamseed.online runs on
        # prod-hetz. Re-activating prod would silently move the domain off
        # Hetzner; only do it as part of a planned migration.
        prod)
            TF_PROVIDER="aws"
            DEPLOY_DOMAIN="dreamseed.online"
            TF_WORKSPACE="prod"
            TARGET_PREFIX="PROD"
            SSH_ATTEMPTS=40
            SSH_INTERVAL=10
            ;;
        dev-aws)
            TF_PROVIDER="aws"
            DEPLOY_DOMAIN="aws.vitalikuts.online"
            TF_WORKSPACE="dev-aws"
            TARGET_PREFIX="DEV_AWS"
            SSH_ATTEMPTS=40
            SSH_INTERVAL=10
            ;;
        dev-hetz)
            TF_PROVIDER="hetzner"
            DEPLOY_DOMAIN="hetz.vitalikuts.online"
            TF_WORKSPACE="dev-hetz"
            TARGET_PREFIX="DEV_HETZ"
            SSH_ATTEMPTS=90
            SSH_INTERVAL=2
            ;;
        prod-hetz)
            TF_PROVIDER="hetzner"
            DEPLOY_DOMAIN="dreamseed.online"
            TF_WORKSPACE="prod-hetz"
            TARGET_PREFIX="PROD_HETZ"
            SSH_ATTEMPTS=90
            SSH_INTERVAL=2
            ;;
        # test = ephemeral restore-test server (created + destroyed by the
        # [B] Restore Test workflow). Reuses dev Hetzner creds/token.
        test)
            TF_PROVIDER="hetzner"
            DEPLOY_DOMAIN="test.vitalikuts.online"
            TF_WORKSPACE="test"
            TARGET_PREFIX="DEV_HETZ"
            SSH_ATTEMPTS=90
            SSH_INTERVAL=2
            ;;
        *)
            echo "Error: unknown target '$TARGET'. Valid: prod, dev-aws, dev-hetz, prod-hetz, test"
            exit 1
            ;;
    esac
    TF_DIR="$SCRIPT_DIR/terraform/$TF_PROVIDER"

    # --offline: resolve the server from the last successful deploy instead of
    # Terraform state. Read-only with respect to Terraform: nothing is planned
    # or applied, so a TFC outage cannot desync state.
    #
    # LAST-RESORT FALLBACK — use only with the owner's explicit confirmation.
    # It does not refresh/verify state, so it must never become the normal
    # deploy path or be used for infrastructure changes.
    if [[ "${OFFLINE_MODE:-false}" == "true" && -z "$EXISTING_IP" ]]; then
        local cached
        cached=$(read_target_ip "$TARGET" 2>/dev/null || true)
        if [[ -z "$cached" ]]; then
            echo "Error: --offline has no cached IP for '$TARGET'."
            echo "  Cache: ${LAST_IP_CACHE:-<unset>}"
            echo "  Run one normal deploy while Terraform is available, or pass -i <IP>."
            exit 1
        fi
        EXISTING_IP="$cached"
        echo "  ⚠ Offline mode: using last known IP $EXISTING_IP for $TARGET (Terraform skipped)"
        echo "    LAST RESORT — owner approval required; state is not refreshed or verified."
    fi
}

run_lint() {
    bash "$SCRIPT_DIR/scripts/lint.sh" --fast
    local rc=$?
    if [[ "$TTY" == "false" ]]; then
        if [[ $rc -eq 0 ]]; then echo "::notice title=Lint::All linters passed"; fi
    fi
    return $rc
}
