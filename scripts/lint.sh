#!/bin/bash
# Unified linter for DreamSeed.
# Single source of truth — CI, deploy.sh --lint, and local dev all call this.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$SCRIPT_DIR"

# ----- Colors (strip in CI / non-TTY) -----
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
CYAN=$'\033[0;36m'
NC=$'\033[0m'
CI_MODE=false
[[ -t 1 ]] || {
    RED=''
    GREEN=''
    YELLOW=''
    CYAN=''
    NC=''
}

# Pinned — Renovate tracks these via renovate.json regex managers.
ZIZMOR_VERSION="1.33.1"
YAMLLINT_VERSION="1.38.0"
RENOVATE_VERSION="45.49.6"

TOOLS=(
    "shellcheck:shellcheck:brew install shellcheck"
    "ruff:ruff:uv tool install ruff"
    "mypy:mypy:uv tool install mypy"
    "ansible-lint:ansible-lint:uv tool install ansible-lint"
    "actionlint:actionlint:brew install actionlint"
    "tflint:tflint:brew trust terraform-linters/tap && brew install --cask terraform-linters/tap/tflint"
    "gitleaks:gitleaks:brew install gitleaks"
    "trivy:trivy:brew install trivy"
    "terraform:terraform:brew install terraform"
    "markdownlint-cli2:markdownlint-cli2:brew install markdownlint-cli2"
    "bats:bats:brew install bats-core"
)

FAILED=false

# ----- Helpers -----

group_start() {
    local n="$1"
    if [[ "$CI_MODE" == "true" ]]; then echo "::group::${n}"; else echo -e "\n  ${CYAN}▶ ${n}${NC}"; fi
}
group_end() { if [[ "$CI_MODE" == "true" ]]; then echo "::endgroup::"; fi; }

print_ok() { echo -e "    ${GREEN}✓${NC} $1"; }
print_fail() {
    echo -e "    ${RED}✗${NC} $1"
    FAILED=true
}
print_skip() { echo -e "    ${YELLOW}⊘${NC} $1"; }

tool_available() {
    command -v "$1" &>/dev/null
}

ci_annotation() {
    local tool="$1" result="$2"
    if [[ "$CI_MODE" != "true" ]]; then return 0; fi
    if [[ "$result" == "pass" ]]; then
        echo "  ${tool}: passed"
    else
        echo "::error title=${tool}::${tool} reported issues"
    fi
}

# Print tracked files containing Cyrillic text (one path per line).
# -P keeps the range as codepoints: a literal Cyrillic pattern here would self-flag.
# -I skips binary files; docs/private/ and CLAUDE.md are gitignored, so they are
# naturally outside the tracked-file set (and checked separately in the audit).
cyrillic_files() {
    local root="${1:-.}"
    # C.UTF-8 keeps \x{...} codepoint-based; in a byte locale PCRE rejects the range.
    LC_ALL=C.UTF-8 git -C "$root" grep -l -I -P '[\x{0400}-\x{052F}]' -- . 2>/dev/null || true
}

# ----- Linters -----

run_shellcheck() {
    group_start "ShellCheck"
    if ! tool_available shellcheck; then
        print_skip "shellcheck not installed"
        group_end
        return 0
    fi

    local sh_files=()
    while IFS= read -r -d '' f; do sh_files+=("$f"); done < <(
        find . -name "*.sh" -not -path "./.git/*" -not -path "./secrets/*" \
            -not -path "./.venv/*" -not -path "./venv/*" -print0
    )

    local rc=0
    if shellcheck --severity=warning "${sh_files[@]}"; then
        print_ok "No errors"
    else
        print_fail "Errors found"
        rc=1
    fi

    if python3 scripts/lint_actions.py; then
        print_ok "Composite actions: no errors"
    else
        print_fail "Composite actions: errors found"
        rc=1
    fi

    if [[ $rc -eq 0 ]]; then
        ci_annotation "ShellCheck" "pass"
    else
        ci_annotation "ShellCheck" "fail"
    fi
    group_end
}

run_ruff() {
    group_start "Ruff (Python)"
    if ! tool_available ruff; then
        print_skip "ruff not installed"
        group_end
        return 0
    fi

    # Whole repo, not just scripts/ — lib/gen_vars.py, tests/, docs/codemap and
    # the chatops helpers are Python too (see ruff.toml for the rule set).
    local rc=0
    if ruff check .; then
        print_ok "Lint: no issues"
    else
        print_fail "Lint: issues found"
        rc=1
    fi
    if ruff format --check .; then
        print_ok "Format: clean"
    else
        print_fail "Format: drift (fix: ruff format .)"
        rc=1
    fi
    if [[ $rc -eq 0 ]]; then
        ci_annotation "Ruff" "pass"
    else
        ci_annotation "Ruff" "fail"
    fi
    group_end
}

run_mypy() {
    group_start "mypy (Python types)"
    if ! tool_available mypy; then
        print_skip "mypy not installed"
        group_end
        return 0
    fi

    local rc=0
    if mypy; then
        print_ok "No type errors"
    else
        print_fail "Type errors found"
        rc=1
    fi
    if [[ $rc -eq 0 ]]; then
        ci_annotation "mypy" "pass"
    else
        ci_annotation "mypy" "fail"
    fi
    group_end
}

run_bats() {
    group_start "Bash unit tests (bats)"
    if ! tool_available bats; then
        print_skip "bats not installed (brew install bats-core)"
        group_end
        return 0
    fi

    if bats --print-output-on-failure tests/bats; then
        print_ok "All tests passed"
        ci_annotation "Bats" "pass"
    else
        print_fail "Tests failed"
        ci_annotation "Bats" "fail"
    fi
    group_end
}

run_actionlint() {
    group_start "actionlint (GitHub Actions)"
    if ! tool_available actionlint; then
        print_skip "actionlint not installed"
        group_end
        return 0
    fi

    # $/... self-repository action refs (GitHub feature 2026-07) are not yet
    # understood by actionlint (rhysd/actionlint#711) — ignore that false error.
    if actionlint -ignore 'specifying action "\$/.+" in invalid format because ref is missing'; then
        print_ok "No issues"
        ci_annotation "actionlint" "pass"
    else
        print_fail "Issues found"
        ci_annotation "actionlint" "fail"
    fi
    group_end
}

run_zizmor() {
    group_start "zizmor (GitHub Actions Security)"
    if ! tool_available uv; then
        print_skip "uv not installed"
        group_end
        return 0
    fi

    if uvx "zizmor==${ZIZMOR_VERSION}" --min-confidence medium .; then
        print_ok "No medium+ confidence issues"
        ci_annotation "zizmor" "pass"
    else
        print_fail "Issues found"
        ci_annotation "zizmor" "fail"
    fi
    group_end
}

run_yamllint() {
    group_start "yamllint (YAML)"
    if ! tool_available uv; then
        print_skip "uv not installed"
        group_end
        return 0
    fi

    if uvx "yamllint==${YAMLLINT_VERSION}" --strict .; then
        print_ok "No issues"
        ci_annotation "yamllint" "pass"
    else
        print_fail "Issues found"
        ci_annotation "yamllint" "fail"
    fi
    group_end
}

run_renovate_validate() {
    group_start "Renovate Config Validator"
    if ! tool_available npx; then
        print_skip "npx not installed"
        group_end
        return 0
    fi

    # Pin renovate so validation is deterministic across machines/CI.
    # managerFilePatterns in renovate.json requires renovate >= 41 (see CLAUDE.md).
    # NPM_CONFIG_LOGLEVEL=error silences npm's engine/deprecation noise (we run on node >= renovate's engines).
    if NPM_CONFIG_LOGLEVEL=error npx --yes --package "renovate@$RENOVATE_VERSION" -- renovate-config-validator 2>&1; then
        print_ok "renovate.json valid"
        ci_annotation "Renovate" "pass"
    else
        print_fail "renovate.json invalid"
        ci_annotation "Renovate" "fail"
    fi
    group_end
}

run_ansible_lint() {
    group_start "Ansible Lint"
    if ! tool_available ansible-lint; then
        print_skip "ansible-lint not installed"
        group_end
        return 0
    fi

    if (cd ansible && ansible-lint .); then
        print_ok "No issues"
        ci_annotation "Ansible Lint" "pass"
    else
        print_fail "Issues found"
        ci_annotation "Ansible Lint" "fail"
    fi
    group_end
}

run_tflint() {
    group_start "TFLint"
    if ! tool_available tflint; then
        print_skip "tflint not installed"
        group_end
        return 0
    fi

    local tf_config="$SCRIPT_DIR/.tflint.hcl"
    for dir in aws hetzner grafana cloudflare gcp; do
        local tf_dir="terraform/$dir"
        [[ ! -d "$tf_dir" ]] && continue
        echo "    Checking $dir..."
        if tflint --chdir="$tf_dir" --config="$tf_config" --init && tflint --chdir="$tf_dir" --config="$tf_config"; then
            print_ok "$dir — clean"
        else
            print_fail "$dir — issues found"
        fi
    done
    ci_annotation "TFLint" "$([[ $FAILED == false ]] && echo pass || echo fail)"
    group_end
}

run_terraform_validate() {
    group_start "Terraform Validate"
    if ! tool_available terraform && ! tool_available tofu; then
        print_skip "terraform/tofu not installed"
        group_end
        return 0
    fi
    local tf
    tf=$(command -v terraform || command -v tofu)

    local dirs=() d i
    for d in terraform/aws terraform/hetzner terraform/grafana terraform/cloudflare terraform/gcp; do
        [[ -d "$d" ]] && dirs+=("$d")
    done

    # Validate the roots in parallel (sequential init+validate was the
    # slowest CI step). Each runs in a subshell (isolated env + vault-trap);
    # status is written to a per-dir temp file, aggregated below.
    local pids=() res_files=()
    for i in "${!dirs[@]}"; do
        d="${dirs[$i]}"
        res_files[$i]=$(mktemp)
        echo "    Validating $d..."
        (
            # Use TF_VAR_ env vars (works with both terraform and tofu validate)
            if [[ "$d" == *"grafana" ]]; then
                export TF_VAR_grafana_cloud_url="http://x"
                export TF_VAR_grafana_cloud_token="x"
                export TF_VAR_sm_access_token="x"
                export TF_VAR_sm_enabled="false"
                export TF_VAR_domain="x"
                export TF_VAR_sm_url="x"
            fi
            if [[ "$d" == *"cloudflare" ]]; then
                export TF_VAR_cloudflare_api_token="x"
                export TF_VAR_domain="x"
            fi

            # Handle ansible-vault encrypted terraform.tfvars (grafana module)
            tfvars_file="$d/terraform.tfvars"
            tfvars_vaulted=""
            if [[ -f "$tfvars_file" ]] && grep -qF '$ANSIBLE_VAULT' < <(head -c 16 "$tfvars_file" 2>/dev/null); then
                tfvars_vaulted="$tfvars_file.vaulted"
                mv "$tfvars_file" "$tfvars_vaulted"
                # Guarantee restore even if interrupted (SIGINT/TERM) between the
                # move above and the restore below; re-raise INT so Ctrl-C still stops.
                trap '[[ -n "${tfvars_vaulted:-}" && -f "$tfvars_vaulted" ]] && mv "$tfvars_vaulted" "$tfvars_file"; trap - EXIT INT TERM; kill -INT $$ 2>/dev/null || true' EXIT INT TERM
            fi

            if "$tf" -chdir="$d" init -backend=false 2>&1 && "$tf" -chdir="$d" validate 2>&1; then
                echo "tf_validate_status=ok"
            else
                echo "tf_validate_status=fail"
            fi

            # Restore vaulted tfvars if we moved it, and disarm the restore trap
            if [[ -n "$tfvars_vaulted" && -f "$tfvars_vaulted" ]]; then
                mv "$tfvars_vaulted" "$tfvars_file"
            fi
            trap - EXIT INT TERM
        ) >"${res_files[$i]}" 2>&1 &
        pids[$i]=$!
    done

    for i in "${!dirs[@]}"; do
        d="${dirs[$i]}"
        # || true: a failed terraform validate exits the subshell non-zero;
        # bare wait would abort the whole lint under set -e before other
        # dirs are reported (status is read from res_files below).
        wait "${pids[$i]}" || true
        if grep -q '^tf_validate_status=ok$' "${res_files[$i]}" 2>/dev/null; then
            print_ok "$d — valid"
        else
            print_fail "$d — validation failed"
            grep -v '^tf_validate_status=' "${res_files[$i]}" 2>/dev/null | tail -5 | sed 's/^/        /' || true
        fi
        rm -f "${res_files[$i]}"
    done
    ci_annotation "Terraform Validate" "$([[ $FAILED == false ]] && echo pass || echo fail)"
    group_end
}

run_terraform_fmt() {
    group_start "Terraform fmt"
    if ! tool_available terraform && ! tool_available tofu; then
        print_skip "terraform/tofu not installed"
        group_end
        return 0
    fi
    local tf
    tf=$(command -v terraform || command -v tofu)

    # Single recursive pass over the whole terraform/ tree (all provider roots).
    # This is the same scope ci.yml used to check with a raw
    # `terraform fmt -check -recursive terraform/` — now one code path for CI,
    # pre-commit and local.
    if "$tf" fmt -check -recursive terraform/; then
        print_ok "All formatted"
        ci_annotation "Terraform fmt" "pass"
    else
        print_fail "Formatting drift (fix: $tf fmt -recursive terraform/)"
        ci_annotation "Terraform fmt" "fail"
    fi
    group_end
}

run_gitleaks() {
    local mode="${1:-working-tree}"
    group_start "Gitleaks (Secrets) — ${mode}"
    if ! tool_available gitleaks; then
        print_skip "gitleaks not installed"
        group_end
        return 0
    fi

    local -a args
    if [[ "$mode" == "full-history" ]]; then
        # CI history scan: strict config, no secrets/ exemption.
        args=(--source . --config .gitleaks.toml)
    else
        # Local working-tree scan: same rules + the gitignored secrets/ path.
        args=(--source . --no-git --config .gitleaks-local.toml)
    fi

    if gitleaks detect "${args[@]}" -v 2>&1; then
        print_ok "No secrets found"
        ci_annotation "Gitleaks" "pass"
    else
        print_fail "Secrets detected"
        ci_annotation "Gitleaks" "fail"
    fi
    group_end
}

run_trivy() {
    group_start "Trivy (IaC Security)"
    if ! tool_available trivy; then
        print_skip "trivy not installed"
        group_end
        return 0
    fi

    if trivy config --severity HIGH,CRITICAL --exit-code 1 terraform/ 2>&1; then
        print_ok "No misconfigurations"
        ci_annotation "Trivy" "pass"
    else
        print_fail "Security issues found"
        ci_annotation "Trivy" "fail"
    fi
    group_end
}

run_markdownlint() {
    group_start "markdownlint (Documentation)"
    if ! tool_available markdownlint-cli2; then
        print_skip "markdownlint-cli2 not installed (brew install markdownlint-cli2)"
        group_end
        return 0
    fi

    # Root/community files are user-facing docs too — keep them in scope.
    if markdownlint-cli2 --config markdownlint-cli2.jsonc \
        "docs/**/*.md" "README.md" "CONTRIBUTING.md" "CODE_OF_CONDUCT.md" ".github/**/*.md"; then
        print_ok "No issues"
        ci_annotation "markdownlint" "pass"
    else
        print_fail "Issues found"
        ci_annotation "markdownlint" "fail"
    fi
    group_end
}

run_language_check() {
    group_start "Language Check"
    local files rc=0
    files="$(cyrillic_files "$SCRIPT_DIR")"
    if [[ -n "$files" ]]; then
        print_fail "Cyrillic text found in tracked files (Russian notes belong only in gitignored docs/private/ and CLAUDE.md)"
        echo "$files" | sed 's/^/    /'
        ci_annotation "Language Check" "fail"
        rc=1
    else
        print_ok "No Cyrillic text in tracked files"
        ci_annotation "Language Check" "pass"
    fi
    group_end
    return $rc
}

run_secrets_audit() {
    group_start "Secrets Audit"
    local issues=0

    # .gitignore check
    if [[ ! -f .gitignore ]]; then
        print_fail ".gitignore not found"
        ((++issues))
    else
        if grep -q "^secrets/" .gitignore && grep -q "^\.env" .gitignore; then
            print_ok ".gitignore looks good (secrets/, .env excluded)"
        else
            print_fail ".gitignore missing some critical excludes (secrets/, .env)"
            ((++issues))
        fi
    fi

    # Tracked secrets
    local tracked_secrets
    tracked_secrets=$(git ls-files 2>/dev/null | grep "^secrets/") || true
    if [[ -n "$tracked_secrets" ]]; then
        print_fail "secrets/ directory is tracked in git"
        echo "$tracked_secrets"
        ((++issues))
    else
        print_ok "secrets/ not tracked"
    fi

    # Internal notes (docs/private/) are gitignored; two files slipped into history in July 2026.
    # No credentials were in them, but they must never be tracked again.
    local tracked_private
    tracked_private=$(git ls-files 2>/dev/null | grep "^docs/private/") || true
    if [[ -n "$tracked_private" ]]; then
        print_fail "docs/private/ is tracked in git (internal notes must stay out)"
        echo "$tracked_private"
        ((++issues))
    else
        print_ok "docs/private/ not tracked"
    fi

    local tracked_env
    # Basename .env or .env.* (real secret files), excluding the empty-value
    # .env.example template and tests/env/*.env contract fixtures (fake values).
    tracked_env=$(git ls-files 2>/dev/null | grep -E '(^|/)\.env($|\.)' | grep -v '\.env\.example$' || true)
    if [[ -n "$tracked_env" ]]; then
        print_fail ".env files are tracked in git"
        echo "$tracked_env"
        ((++issues))
    else
        print_ok "No .env files tracked"
    fi

    # .service files (templates .service.j2 are safe)
    local tracked_svc
    tracked_svc=$(git ls-files 2>/dev/null | grep "\.service$") || true
    if [[ -n "$tracked_svc" ]]; then
        print_fail ".service files are tracked in git"
        echo "$tracked_svc"
        ((++issues))
    else
        local tracked_svc_j2
        tracked_svc_j2=$(git ls-files 2>/dev/null | grep "\.service\.j2$") || true
        if [[ -n "$tracked_svc_j2" ]]; then
            print_ok "Only .service.j2 templates tracked (safe)"
        else
            print_ok "No .service files tracked"
        fi
    fi

    # Private keys
    local tracked_keys
    tracked_keys=$(git ls-files 2>/dev/null | grep -E '\.(pem|key|rsa)$') || true
    if [[ -n "$tracked_keys" ]]; then
        print_fail "Private key files tracked in git"
        echo "$tracked_keys"
        ((++issues))
    else
        print_ok "No private keys tracked"
    fi

    # CLAUDE.md (must not be tracked — contains internal project context)
    if grep -q "^CLAUDE.md" < <(git ls-files 2>/dev/null); then
        print_fail "CLAUDE.md is tracked in git"
        ((++issues))
    else
        print_ok "CLAUDE.md not tracked"
    fi

    # Hardcoded secrets in tracked code (line-level filtering to avoid false positives)
    local patterns=("password=\"" "token=\"" "TG_TOKEN=" "AWS_SECRET_KEY=" "AWS_SECRET_ACCESS_KEY=" "api_key=" "private_key" "Authorization: Bearer")
    local found=0
    for pat in "${patterns[@]}"; do
        if grep -q "." < <(git grep -n "$pat" HEAD 2>/dev/null |
            grep -v "^HEAD:secrets/" |
            grep -v "\.example:" |
            grep -v "^HEAD:\.github/" |
            grep -v "^HEAD:scripts/lint.sh:" |
            grep -v "\.md:" |
            grep -v "{{ " |
            grep -v '\$'); then
            ((++found))
        fi
    done
    if [[ $found -gt 0 ]]; then
        print_fail "Potential hardcoded secrets found ($found patterns)"
        ((++issues))
    else
        print_ok "No hardcoded secrets"
    fi

    # Tracked files must stay in English; Russian internal notes are gitignored.
    if ! run_language_check; then
        ((++issues))
    fi

    if [[ $issues -eq 0 ]]; then
        print_ok "All secrets checks passed"
        ci_annotation "Secrets Audit" "pass"
    else
        ci_annotation "Secrets Audit" "fail"
    fi
    group_end
}

run_cloudflare_ips() {
    group_start "Cloudflare Real IP Ranges"
    local file="$SCRIPT_DIR/ansible-roles/nginx/files/cloudflare-realip.conf"
    if [[ ! -f "$file" ]]; then
        print_skip "cloudflare-realip.conf not found"
        group_end
        return 0
    fi

    local cf_ipv4 cf_ipv6 local_ips
    cf_ipv4=$(curl -sL --max-time 10 https://www.cloudflare.com/ips-v4 2>/dev/null || echo "")
    cf_ipv6=$(curl -sL --max-time 10 https://www.cloudflare.com/ips-v6 2>/dev/null || echo "")
    if [[ -z "$cf_ipv4" ]]; then
        print_skip "Cannot fetch Cloudflare IPs (offline?)"
        group_end
        return 0
    fi

    local_ips=$(grep 'set_real_ip_from' "$file" | awk '{print $2}' | sed 's/;//' | sort)
    local online_ips
    online_ips=$(printf '%s\n%s\n' "$cf_ipv4" "$cf_ipv6" | sort)

    if [[ "$local_ips" != "$online_ips" ]]; then
        print_fail "Cloudflare IP ranges differ from official list"
        local missing
        missing=$(diff <(echo "$local_ips") <(echo "$online_ips") 2>/dev/null | grep '>' | sed 's/^> //' || true)
        local extra
        extra=$(diff <(echo "$local_ips") <(echo "$online_ips") 2>/dev/null | grep '<' | sed 's/^< //' || true)
        [[ -n "$missing" ]] && echo "    Missing: $(echo "$missing" | tr '\n' ' ')"
        [[ -n "$extra" ]] && echo "    Extra (remove): $(echo "$extra" | tr '\n' ' ')"
        ci_annotation "Cloudflare IPs" "fail"
    else
        print_ok "Cloudflare IP ranges are up-to-date"
        ci_annotation "Cloudflare IPs" "pass"
    fi
    group_end
}

# ----- Summary -----

print_summary() {
    echo ""
    if $CI_MODE; then echo "::group::Summary"; fi
    echo "  ════════════════════════════════════════════"
    if [[ "$FAILED" == "true" ]]; then
        echo "  ${RED}✗ Some linters reported issues${NC}"
        echo ""
        if $CI_MODE; then echo "::endgroup::"; fi
        return 1
    else
        echo "  ${GREEN}✓ All linters passed${NC}"
        echo ""
        if $CI_MODE; then echo "::endgroup::"; fi
        return 0
    fi
}

list_tools() {
    echo ""
    echo "  ${CYAN}Available linters:${NC}"
    echo ""
    for entry in "${TOOLS[@]}"; do
        local bin="${entry%%:*}"
        local rest="${entry#*:}"
        local name="${rest%%:*}"
        local install="${rest##*:}"
        if tool_available "$bin"; then
            echo "    ${GREEN}✓${NC} $name"
        else
            echo "    ${YELLOW}⊘${NC} $name ($install)"
        fi
    done
    echo ""
    $FAILED && return 1 || return 0
}

# ----- Main -----

# Sourced by tests/bats/language.bats to exercise the helpers without running linters.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
    return 0
fi

usage() {
    cat <<EOF
DreamSeed Unified Linter

Usage: $0 [OPTIONS]

OPTIONS:
  --fast              Quick check: shellcheck + ruff + ansible-lint + actionlint + zizmor + yamllint (default)
  --full              All linters (fast + tflint + terraform validate + gitleaks + trivy + secrets)
  --ci                CI mode (::group::/::error:: annotations)

  --shellcheck        Run only shellcheck
  --ruff              Run only ruff (lint + format check)
  --bats              Run only the bash unit tests (bats)
  --ansible-lint      Run only ansible-lint

  --actionlint        Run only actionlint (GitHub Actions workflows)
  --zizmor            Run only zizmor (GitHub Actions security)
  --yamllint          Run only yamllint (YAML)
  --renovate          Run only renovate config validator
  --tflint            Run only tflint
  --fmt               Run only terraform fmt
  --validate-terraform Run only terraform validate
  --gitleaks          Run only gitleaks (working tree)
  --gitleaks-full-history Run only gitleaks (full git history, slower)
  --trivy             Run only trivy
  --markdownlint      Run only markdownlint (docs/)
  --secrets           Run only secrets audit
  --cloudflare-ips    Run only Cloudflare real IP range check

  --list              Show available tools and their status
  -h, --help          Show this help

EXAMPLES:
  $0 --fast            # Before deploy
  $0 --full --ci       # Full check in GitHub Actions
  $0 --shellcheck      # Single linter
EOF
}

run_fast() {
    run_shellcheck
    run_ruff
    run_mypy
    run_bats
    run_ansible_lint
    run_actionlint
    run_zizmor
    run_yamllint
    run_renovate_validate
    run_markdownlint
    run_cloudflare_ips
}

run_full() {
    run_fast
    run_terraform_fmt
    run_tflint
    run_terraform_validate
    run_gitleaks
    run_trivy
    run_secrets_audit
}

MODE="fast"

[[ $# -eq 0 ]] && set -- --fast

while [[ $# -gt 0 ]]; do
    case "$1" in
        --fast)
            MODE="fast"
            shift
            ;;
        --full)
            MODE="full"
            shift
            ;;
        --ci)
            CI_MODE=true
            shift
            ;;
        --shellcheck)
            MODE="shellcheck"
            shift
            ;;
        --ruff)
            MODE="ruff"
            shift
            ;;
        --mypy)
            MODE="mypy"
            shift
            ;;
        --bats)
            MODE="bats"
            shift
            ;;
        --ansible-lint)
            MODE="ansible-lint"
            shift
            ;;
        --actionlint)
            MODE="actionlint"
            shift
            ;;
        --zizmor)
            MODE="zizmor"
            shift
            ;;
        --yamllint)
            MODE="yamllint"
            shift
            ;;
        --renovate)
            MODE="renovate"
            shift
            ;;
        --tflint)
            MODE="tflint"
            shift
            ;;
        --fmt)
            MODE="terraform-fmt"
            shift
            ;;
        --validate-terraform)
            MODE="terraform-validate"
            shift
            ;;
        --gitleaks)
            MODE="gitleaks"
            shift
            ;;
        --gitleaks-full-history)
            MODE="gitleaks-full-history"
            shift
            ;;
        --trivy)
            MODE="trivy"
            shift
            ;;
        --markdownlint)
            MODE="markdownlint"
            shift
            ;;
        --secrets)
            MODE="secrets"
            shift
            ;;
        --cloudflare-ips)
            MODE="cloudflare-ips"
            shift
            ;;
        --list)
            MODE="list"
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

case "$MODE" in
    fast) run_fast ;;
    full) run_full ;;
    shellcheck) run_shellcheck ;;
    ruff) run_ruff ;;
    mypy) run_mypy ;;
    bats) run_bats ;;
    ansible-lint) run_ansible_lint ;;
    actionlint) run_actionlint ;;
    zizmor) run_zizmor ;;
    yamllint) run_yamllint ;;
    renovate) run_renovate_validate ;;
    tflint) run_tflint ;;
    terraform-fmt) run_terraform_fmt ;;
    terraform-validate) run_terraform_validate ;;
    gitleaks) run_gitleaks ;;
    gitleaks-full-history) run_gitleaks "full-history" ;;
    trivy) run_trivy ;;
    markdownlint) run_markdownlint ;;
    secrets) run_secrets_audit ;;
    cloudflare-ips) run_cloudflare_ips ;;
    list) list_tools ;;
    *)
        echo "Unknown mode"
        usage
        exit 1
        ;;
esac

print_summary || exit 1
