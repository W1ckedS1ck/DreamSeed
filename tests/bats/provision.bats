#!/usr/bin/env bats
# Unit tests for the tfstate backup in lib/provision.sh.
# Vault/terraform are stubbed; sourcing the lib defines functions only (the
# deploy main flow lives in deploy.sh), so no real deploy or tfstate is touched.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TMP="$BATS_TEST_TMPDIR"
    BIN="$TMP/bin"
    SCRIPT_DIR="$TMP/repo"
    mkdir -p "$BIN" "$SCRIPT_DIR" "$TMP/logs"

    ORIG_PATH="$PATH"
    export BIN SCRIPT_DIR
    export LOG="$TMP/logs/deploy.log"
    export DEPLOY_TF_LOG="$TMP/logs/terraform.log"
    : >"$LOG"
    : >"$DEPLOY_TF_LOG"

    export TARGET="dev-hetz"
    export TF_WORKSPACE="DEV_HETZ"
    export SKIP_TERRAFORM=false
    export EXISTING_IP=""
    export SERVER_IP=""
    export FAKE_STATE="state-contents-with-secrets"
    export VAULT_CALLS="$TMP/vault_calls"
    export VAULT_FAIL_CALL=0
    export APPLY_MARKER="$TMP/apply_called"

    # Stub ansible-vault: successful encrypt prefixes a vault header; a call
    # numbered VAULT_FAIL_CALL fails without touching the file (simulating a
    # vault error that would otherwise leave plaintext state on disk).
    cat >"$BIN/ansible-vault" <<'EOF'
#!/bin/bash
n=0
[[ -f "$VAULT_CALLS" ]] && n=$(cat "$VAULT_CALLS")
n=$((n + 1))
echo "$n" >"$VAULT_CALLS"
[[ "$n" == "$VAULT_FAIL_CALL" ]] && exit 1
f="$2"
{ printf '$ANSIBLE_VAULT;1.1;AES256\n'; cat "$f"; } >"$f.cipher" || exit 1
mv "$f.cipher" "$f"
EOF
    chmod +x "$BIN/ansible-vault"
    export PATH="$BIN:$PATH"

    # shellcheck source=/dev/null
    source "$REPO_ROOT/lib/helpers.sh"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/lib/provision.sh"

    # Stubs for the deploy runner's step/log helpers and Terraform wrapper.
    log() { echo "[stub] $*" >>"$LOG"; }
    step_start() { log "start: $*"; }
    step_ok() { log "ok: $*"; }
    step_fail() {
        log "FAIL: $*"
        echo "STEP_FAIL: $*"
        exit 1
    }
    export_tf_env() { :; }
    terraform_init_if_needed() { return 0; }
    terraform_select_workspace() { return 0; }
    _tf() {
        case "$1" in
        state) [[ "$2" == "pull" ]] && printf '%s' "$FAKE_STATE" ;;
        output) printf '203.0.113.7' ;;
        apply) : >"$APPLY_MARKER" ;;
        esac
        return 0
    }
}

teardown() {
    export PATH="$ORIG_PATH"
    # Belt and braces: stub scratch files live beside their target under
    # BATS_TEST_TMPDIR; never let a stray *.cipher escape into the repo root.
    rm -f "$TMP"/*.cipher "$TMP"/repo/secrets/tfstate-backup/*.cipher 2>/dev/null || true
}

# deploy.sh runs with `set -e`; step_fail exits there, not just returns.
invoke_terraform() {
    set -e
    run_terraform
}

@test "vault success keeps encrypted state and deploy proceeds unchanged" {
    run invoke_terraform
    [ "$status" -eq 0 ]
    [[ "$output" == *"Pre-apply state backed up (encrypted)"* ]]

    pre="$SCRIPT_DIR/secrets/tfstate-backup/DEV_HETZ_pre.tfstate"
    [ -f "$pre" ]
    run cat "$pre"
    [ "$output" = '$ANSIBLE_VAULT;1.1;AES256
state-contents-with-secrets' ]
    [ -f "$APPLY_MARKER" ]
    [ "$(cat "$VAULT_CALLS")" = "2" ]
}

@test "failed vault encryption removes plaintext and returns non-zero" {
    f="$TMP/plain.tfstate"
    printf 'secret' >"$f"
    export VAULT_FAIL_CALL=1

    run _vault_encrypt_backup "$f"
    [ "$status" -ne 0 ]
    [ ! -e "$f" ]
    run cat "$LOG"
    [[ "$output" == *"plaintext backup removed"* ]]
}

@test "pre-apply encryption failure aborts the deploy before terraform apply" {
    export VAULT_FAIL_CALL=1

    run invoke_terraform
    [ "$status" -eq 1 ]
    [[ "$output" == *"STEP_FAIL: Vault encrypt failed for pre-apply"* ]]
    [ ! -f "$APPLY_MARKER" ]
    [ ! -e "$SCRIPT_DIR/secrets/tfstate-backup/DEV_HETZ_pre.tfstate" ]
    run cat "$LOG"
    [[ "$output" == *"FAIL: Vault encrypt failed for pre-apply"* ]]
}

@test "post-apply encryption failure also aborts and leaves no plaintext" {
    export VAULT_FAIL_CALL=2

    run invoke_terraform
    [ "$status" -eq 1 ]
    [[ "$output" == *"STEP_FAIL: Vault encrypt failed for post-apply"* ]]
    [ -f "$APPLY_MARKER" ]
    post_count=$(find "$SCRIPT_DIR/secrets/tfstate-backup" -type f -name 'DEV_HETZ_[0-9]*.tfstate' | wc -l)
    [ "$post_count" -eq 0 ]
}

@test "cleanup removes plaintext tfstate tracked before an interrupted encrypt" {
    f="$SCRIPT_DIR/secrets/tfstate-backup/DEV_HETZ_pre.tfstate"
    mkdir -p "$(dirname "$f")"
    printf 'secret' >"$f"
    # shellcheck disable=SC2034  # consumed by cleanup() sourced above
    TF_STATE_PLAINTEXT="$f"

    run cleanup
    [ "$status" -eq 0 ]
    [ ! -e "$f" ]
}
