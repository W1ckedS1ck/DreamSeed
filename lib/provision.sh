# Terraform provisioning for deploy.sh
# shellcheck shell=bash
# Sourced by deploy.sh — do not execute directly.

# Encrypt a tfstate backup with ansible-vault (state contains secrets: user_data,
# keys, IPs). Encryption is mandatory: on failure the plaintext artifact is
# destroyed and the caller aborts — never leave raw state behind.
_vault_encrypt_backup() {
    local f="$1"
    local pw="${VAULT_PASSWORD_FILE:-$HOME/.vault_pass_dreamseed}"
    if ansible-vault encrypt "$f" --vault-password-file "$pw" >/dev/null 2>&1; then
        return 0
    fi
    # Fail closed: shred the unencrypted state before reporting failure.
    if command -v shred &>/dev/null; then
        shred -u "$f" 2>/dev/null || rm -f "$f" 2>/dev/null || true
    else
        rm -f "$f" 2>/dev/null || true
    fi
    echo "  ✗ Vault encrypt failed — plaintext backup removed: $f" | tee -a "$LOG"
    return 1
}

# Printed when Terraform cannot start (backend/CLI outage). Points at the
# Ansible-only path so a config deploy is never blocked by TFC being down.
# That path is a LAST RESORT and requires the owner's explicit confirmation:
# it skips state refresh, so it must never be used for infrastructure changes.
warn_offline_fallback() {
    local cached web_flag="-n"
    [[ "$WEB_SERVER" == "apache" ]] && web_flag="-a"
    cached=$(read_target_ip "${TARGET:-}" 2>/dev/null || true)
    echo ""
    if [[ -n "$cached" ]]; then
        echo "  Terraform is unavailable — reconfigure the existing server instead:"
        echo "    ./deploy.sh ${TARGET:-<target>} $web_flag --offline"
        echo "  Cached IP: $cached"
        echo "  LAST RESORT — owner approval required; state is not refreshed or verified."
    else
        echo "  No cached IP for ${TARGET:-<target>} yet."
        echo "  Pass -i <IP> to reconfigure an existing server without Terraform."
    fi
}

run_terraform() {
    # shellcheck disable=SC2034  # TF_STATE_PLAINTEXT is read by cleanup() in lib/helpers.sh via deploy.sh's EXIT trap
    if [[ "$SKIP_TERRAFORM" == "false" ]]; then
        step_start "Terraform init + apply ($TARGET)"
        export_tf_env

        terraform_init_if_needed || {
            echo "Terraform init failed"
            tail -30 "$DEPLOY_TF_LOG"
            warn_offline_fallback
            step_fail "Terraform init failed"
        }
        terraform_select_workspace || step_fail "Failed to select workspace: $TF_WORKSPACE"
        _tf validate -no-color >>"$DEPLOY_TF_LOG" 2>&1 || step_fail "Terraform config invalid"

        local bk="$SCRIPT_DIR/secrets/tfstate-backup"
        mkdir -p "$bk"
        # Track the plaintext path until encryption succeeds so the EXIT trap
        # (cleanup in lib/helpers.sh) can shred it if the deploy aborts.
        TF_STATE_PLAINTEXT="$bk/${TF_WORKSPACE}_pre.tfstate"
        if _tf state pull >"$bk/${TF_WORKSPACE}_pre.tfstate" 2>/dev/null && [[ -s "$bk/${TF_WORKSPACE}_pre.tfstate" ]]; then
            chmod 600 "$bk/${TF_WORKSPACE}_pre.tfstate"
            _vault_encrypt_backup "$bk/${TF_WORKSPACE}_pre.tfstate" || step_fail "Vault encrypt failed for pre-apply state backup — deploy aborted"
            TF_STATE_PLAINTEXT=
            echo "  ✓ Pre-apply state backed up (encrypted)"
        else
            rm -f "$bk/${TF_WORKSPACE}_pre.tfstate" 2>/dev/null
            TF_STATE_PLAINTEXT=
        fi

        if _tf apply -auto-approve -no-color >>"$DEPLOY_TF_LOG" 2>&1; then
            :
        else
            tail -30 "$DEPLOY_TF_LOG"
            if [[ -f "$bk/${TF_WORKSPACE}_pre.tfstate" ]]; then
                echo "  ⚠ Apply failed. Rollback with:"
                echo "    cd ${TF_DIR} && ansible-vault decrypt ${bk}/${TF_WORKSPACE}_pre.tfstate --output - --vault-password-file ~/.vault_pass_dreamseed | ${TERRAFORM} state push - -force"
            fi
            step_fail "Terraform apply failed"
        fi

        SERVER_IP=$(_tf output -raw server_ipv4 2>>"$DEPLOY_TF_LOG") || step_fail "Could not get server IP"
        [[ -z "$SERVER_IP" ]] && step_fail "Empty IP from Terraform"
        [[ "$SERVER_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || step_fail "Invalid IP from Terraform: $SERVER_IP"
        export SERVER_IP

        local TF_STATE_BACKUP_TMP
        TF_STATE_BACKUP_TMP=$(mktemp)
        chmod 600 "$TF_STATE_BACKUP_TMP"
        if _tf state pull >"$TF_STATE_BACKUP_TMP" 2>/dev/null && [[ -s "$TF_STATE_BACKUP_TMP" ]]; then
            local post_backup
            post_backup="$bk/${TF_WORKSPACE}_$(date +%Y%m%d_%H%M%S).tfstate"
            mv "$TF_STATE_BACKUP_TMP" "$post_backup"
            TF_STATE_BACKUP_TMP=
            TF_STATE_PLAINTEXT="$post_backup"
            _vault_encrypt_backup "$post_backup" >/dev/null || step_fail "Vault encrypt failed for post-apply state backup — deploy aborted"
            TF_STATE_PLAINTEXT=
            ls -1t "$bk/${TF_WORKSPACE}"_[0-9]*.tfstate 2>/dev/null | tail -n +6 | xargs rm -f 2>/dev/null || true
        else
            rm -f "$TF_STATE_BACKUP_TMP"
            TF_STATE_BACKUP_TMP=
            echo "  ⚠ Post-apply state backup failed (empty or error)" | tee -a "$LOG"
        fi
        step_ok
    else
        step_start "Using existing server"
        SERVER_IP="$EXISTING_IP"
        [[ "$SERVER_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || step_fail "Invalid IP passed to -i: $SERVER_IP"
        export SERVER_IP
        step_ok
    fi
}
