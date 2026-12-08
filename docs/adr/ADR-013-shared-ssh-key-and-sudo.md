# ADR-013: Shared SSH key and passwordless sudo on dev/prod hosts

- **Status:** Accepted (owner decision)
- **Date:** 2026-12-07

## Context

Cloud-init creates the `ubuntu` account with `ubuntu ALL=(ALL) NOPASSWD:ALL`, and Ansible
needs passwordless sudo to manage packages, systemd and configuration. SSH is key-only
(`PermitRootLogin no`, `PasswordAuthentication no`, `AllowUsers ubuntu`, locked passwords).

One ed25519 key (`SSH_PRIVATE_KEY`) is used both by the owner for interactive access and by
every automation workflow that connects over SSH: Deploy, Restore Test, Health Check,
Rollback, CI and Terraform Apply. The same public key is therefore present in
`/home/ubuntu/.ssh/authorized_keys` on each host.

Alternatives were evaluated on 2026-12-07:

- **`from=` restriction on the CI key.** GitHub publishes 8,350 Actions egress CIDRs, which
  rotate weekly. Rendering all of them into `authorized_keys` is impractical and fragile.
- **SSH CA with short-lived certificates.** Cleanest option (a leaked private key alone is
  useless, certificates expire in minutes), but it requires a CA secret, certificate signing
  in `setup-secrets` and updates to every workflow. ~2–3 hours of work.
- **Separate static CI key without source restriction.** Simpler, but still a long-lived key
  with the same root blast radius if the GitHub Secret leaks.

## Decision

Keep the shared key and passwordless sudo for the current single-owner setup. Treat this as
an accepted residual risk, not an oversight. Keep the compensating controls in place:

- key-only SSH, root login disabled, `MaxAuthTries 3`, `AllowUsers ubuntu`;
- six fail2ban jails with `recidive` escalation and Cloudflare edge bans;
- cloud firewall: SSH reachable from anywhere, 80/443 only from Cloudflare ranges;
- one managed sudoers rule (`/etc/sudoers.d/99-ubuntu`, mode `0440`), no cloud-init duplicate;
- root's `authorized_keys` removed, `ubuntu`'s keys deduplicated at provision and on deploy;
- no secret values in git; secrets live in Ansible Vault / GitHub Secrets;
- weekly full DR drill on an ephemeral `test` host, so key and sudo paths are exercised often.

## Consequences

- Compromise of the owner's workstation or of the `SSH_PRIVATE_KEY` GitHub Secret yields
  passwordless root on every host. There is no per-key attribution in `auth.log`.
- Automation that opens many short SSH connections can trip the sshd fail2ban jail (no
  `ignoreip`); this is a known availability nuisance, not a security failure.
- This decision is consistent with ADR-001/ADR-002 (single maintainer, repository-scoped
  secrets). It must be revisited if a second maintainer or any external collaborator is
  added, if the shared secret is suspected compromised, or if GitHub offers stable egress
  ranges. The migration path is the SSH CA option above.
- Both `root` and `ubuntu` passwords are locked (`passwd -S` reports `L`). Therefore
  password ageing (`chage` shows 99999 days despite `login.defs` `PASS_MAX_DAYS=90`),
  `pam_faillock` and stricter `pam_pwquality` thresholds are intentionally not enforced.
  Repeated authentication attempts are limited by `MaxAuthTries 3` and the fail2ban
  `sshd` jail instead. Revisit if password authentication is ever enabled or a second
  human account appears; PAM changes are treated as high-risk because a mistake can
  block both console and SSH access.
- Prod hosts keep the same model; the approval gate is in GitHub Environments, not in SSH.
