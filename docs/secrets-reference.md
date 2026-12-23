# GitHub Secrets Reference

Inventory of the GitHub Secrets and Actions Variables used by the workflows in the [`DreamSeed`](https://github.com/W1ckedS1ck/DreamSeed) repository. Names only — values are never documented.

> **Scope (verified 2026-12-07):** the API reports **54 secrets, all repository-level; 0 environment-scoped**. Environment-scoped secrets are a separate proposal; this page records the current state only.
>
> Continuously updated — see [Releases](https://github.com/W1ckedS1ck/DreamSeed/releases) for the changelog.

---

## Required (all targets)

| Secret / Var | Purpose | Used in |
|-------------|---------|---------|
| `TG_TOKEN` | Telegram bot token | `deploy.yml`, `test-restore.yml`, `health-check.yml`, `rollback.yml`, `drift-detection.yml`, `github-posture.yml` |
| `TG_CHAT_ID` (var) | Telegram chat ID | `deploy.yml`, `test-restore.yml`, `health-check.yml`, `rollback.yml`, `drift-detection.yml`, `github-posture.yml` |
| `TG_THREAD_ID` (var) | Telegram thread/topic ID | Same |
| `DB_PASS` | MySQL password for MODX | `deploy.yml`, `test-restore.yml` |
| `GRAFANA_PASS` | Grafana admin password | `deploy.yml`, `test-restore.yml` |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API (DNS certbot + auto DNS update) | `deploy.yml`, `test-restore.yml`, `drift-detection.yml`, `terraform-apply.yml` |
| `CLOUDFLARE_FIREWALL_TOKEN` | Cloudflare API (fail2ban edge bans, `Zone → Firewall Services → Edit`) | `deploy.yml`, `test-restore.yml` → `security` role |
| `SSH_PRIVATE_KEY` | Deploy SSH key (Ansible) | `deploy.yml`, `test-restore.yml`, `health-check.yml`, `rollback.yml`, `ci.yml` |
| `VAULT_PASSWORD` | Ansible-vault password | `deploy.yml`, `test-restore.yml`, `rollback.yml`, `health-check.yml`, `ci.yml` |
| `TF_API_TOKEN` | Terraform Cloud API token | All workflows except `ci.yml`, `chatops-deploy.yml`, `docs.yml` |
| `RCLONE_CONF_BASE64` | Rclone config for Google Drive (backups) | `deploy.yml`, `test-restore.yml` |
| `RCLONE_CRYPT_PASSWORD` | Password for `gdrive-crypt` encrypted remote (AES-256) | `deploy.yml`, `test-restore.yml` → `rclone_config.yml` |
| `BETTERUPTIME_API_TOKEN` | Better Stack API (heartbeats, monitors, status page) | `deploy.yml`, `test-restore.yml` |
| `UBUNTU_PRO_TOKEN` | Ubuntu Pro subscription token | `deploy.yml`, `test-restore.yml`, `setup-env` → Ansible (playbook-01/09) — not in Terraform/cloud-init |
| `EMAIL_USER` / `EMAIL_PASS` / `SMTP_SERVER` / `SMTP_PORT` | Legacy SMTP credentials — **reserved, not consumed anywhere** (present in `.env.example` only — not exported by preflight, no workflow or role reads them) | — |

---

## GitHub Variables (not Secrets)

These are set as GitHub Actions **Variables**, not Secrets. They are not sensitive and visible in plain text.

| Variable | Purpose | Used in |
|----------|---------|---------|
| `FARO_COLLECTOR_URL` | Grafana Faro collector URL for frontend telemetry | `deploy.yml` |
| `FARO_COLLECTOR_URL_PROD` | Faro collector override for prod targets (`.env` name `PROD_FARO_COLLECTOR_URL`) | `deploy.yml` |
| `FARO_APP_NAME` | Grafana Faro application name | *(not a secret/var — auto-derived from domain in `group_vars/all.yml`)* |
| `LOKI_URL` | Loki push endpoint for log shipping (dev tenant; prod uses `LOKI_URL_PROD`) | `deploy.yml` |
| `LOKI_USERNAME` | Loki username — numeric instance ID of the **dev** stack's Loki | `deploy.yml` |
| `LOKI_URL_PROD` | Loki push endpoint for the **prod** stack (`logs-prod-036`) | `deploy.yml` |
| `LOKI_USERNAME_PROD` | Loki instance ID of the **prod** stack (`1630689`) | `deploy.yml` |
| `GCP_IMAGE` | Source image for the GCP dev stand (repository variable; overrides the workflow fallback) | `gcp-instance.yml` |

`GCP_PRESET` and `GCP_NAME` are **not defined** as repository variables. The workflow uses their
fallbacks: `vars.GCP_PRESET || 'paid'` and `vars.GCP_NAME || 'dreamseed-gcp'`
(`.github/workflows/gcp-instance.yml:65-67`). Setting either variable changes behaviour without a
code change, so their absence is the current, verified state.

---

## SSH keys

| Secret | Purpose | Used in |
|--------|---------|---------|
| `SSH_PRIVATE_KEY` | Deploy key (Ansible) | See above |
| `USER_SSH_PUBLIC_KEY` | Developer's public key → `ADDITIONAL_SSH_KEYS` | `deploy.yml`, `test-restore.yml` |
| `VITALI_SSH_PUBLIC_KEY` | Vitali's public key → `ADDITIONAL_SSH_KEYS` + AWS prod Terraform | `deploy.yml`, `test-restore.yml`, `terraform-apply.yml` |
| `PROD_HOST_SSH_PUBLIC_KEY` | Public key of the prod-hetz host user (`dev@dreamseed-prod-hetz`) → `ADDITIONAL_SSH_KEYS` | `deploy.yml` |

---

## AWS

> ⚠️ **Current state:** both AWS credential pairs are expired. AWS targets are
> dormant; `dev-aws` drift cannot authenticate and `terraform-apply`/`deploy`
> for AWS cannot run until access is restored and GitHub OIDC is bootstrapped.
> The live platform runs on Hetzner (`prod-hetz`).

### prod

| Secret | Purpose | Used in |
|--------|---------|---------|
| `PROD_ACCESS_KEY` | AWS Access Key | `deploy.yml`, `terraform-apply.yml`, `drift-detection.yml` |
| `PROD_SECRET_KEY` | AWS Secret Key | Same |
| `PROD_REGION` | AWS region (`us-west-1`) | Same |

### dev-aws

| Secret | Purpose | Used in |
|--------|---------|---------|
| `DEV_AWS_ACCESS_KEY` | AWS Access Key | `deploy.yml`, `test-restore.yml`, `terraform-apply.yml`, `drift-detection.yml` |
| `DEV_AWS_SECRET_KEY` | AWS Secret Key | Same |
| `DEV_AWS_REGION` | AWS region (`us-west-1`) | Same |

---

## Hetzner

| Secret | Target | Purpose | Used in |
|--------|--------|---------|---------|
| `HCLOUD_TOKEN` | dev-hetz | Hetzner Cloud API token | `deploy.yml`, `test-restore.yml`, `drift-detection.yml`, `terraform-apply.yml`, `ci.yml` |
| `PROD_HETZ_HCLOUD_TOKEN` | prod-hetz | Hetzner Cloud API token | `deploy.yml`, `drift-detection.yml`, `terraform-apply.yml` |

---

## GCP (dev stand only)

Required **only** for the standalone GCP sidecar workflow (`.github/workflows/gcp-instance.yml`),
not for any `deploy.sh` target. They are repo-level secrets, like every other secret here.

| Secret | Purpose | Used in |
|--------|---------|---------|
| `GCP_PROJECT_ID` | GCP project id passed to Terraform as `project_id` | `gcp-instance.yml` (apply + destroy) |
| `GCP_SA_KEY` | Service-account JSON with compute/IAM/serviceusage admin on that project; written to a `0600` file on the runner | `gcp-instance.yml` (apply + destroy) |
| `GCP_SSH_PUBLIC_KEY` | Public key content installed for the `ubuntu` user on the stand | `gcp-instance.yml` (apply + destroy) |

The same workflow also needs the already-listed `TF_API_TOKEN` (Terraform Cloud). `GCP_IMAGE`,
`GCP_PRESET` and `GCP_NAME` are **variables**, not secrets — see the Variables section above for
which one is actually defined. See [docs/gcp-sidecar.md](gcp-sidecar.md) and ADR-009.

---

## Grafana Cloud

### Prometheus remote_write (vmagent → hosted metrics)

The URL points to the Prometheus endpoint, **not** the Grafana instance.

| Secret | Env | Purpose | Used in |
|--------|-----|---------|---------|
| `DEV_GRAFANA_CLOUD_URL` | dev | Prometheus remote_write endpoint (e.g. `prometheus-prod-39-prod-eu-north-0.grafana.net`) | `deploy.yml`, `test-restore.yml` |
| `DEV_GRAFANA_CLOUD_USERNAME` | dev | vmagent username (numeric instance ID) | `deploy.yml`, `test-restore.yml` |
| `DEV_GRAFANA_CLOUD_TOKEN` | dev | Cloud Access Policy token for vmagent (`glc_*`, scope=metrics:write) | `deploy.yml`, `test-restore.yml` |
| `PROD_GRAFANA_CLOUD_URL` | prod | Prometheus remote_write endpoint | `deploy.yml` |
| `PROD_GRAFANA_CLOUD_USERNAME` | prod | vmagent username (numeric instance ID) | `deploy.yml` |
| `PROD_GRAFANA_CLOUD_TOKEN` | prod | Cloud Access Policy token for vmagent (`glc_*`, scope=metrics:write) | `deploy.yml` |

### Terraform (Grafana API — dashboards, folders, SM)

Uses the Grafana **instance** URL (`*.grafana.net`), NOT the Prometheus endpoint.
Instance URL is hardcoded in `grafana-cloud.yml`, not stored in secrets. The dev
instances to monitor are selected per run with the `dev_instances` input.

> ⚠ **Source of truth = GitHub Secrets.** The `grafana-cloud.yml` workflow reads these from
> GitHub Secrets, NOT from `secrets/.env`. The vault copies can drift out of date (Grafana Cloud
> tokens are routinely rotated) — if a manual/local check returns `401 Invalid API key`, verify
> the GitHub Secret first. They are kept in `secrets/.env` only for reference and manual checks.

| Secret | Env | Purpose | Used in |
|--------|-----|---------|---------|
| `DEV_GRAFANA_CLOUD_SA_TOKEN` | dev | Service Account token for Terraform (`glsa_*`, role=Admin) | `grafana-cloud.yml`, `drift-detection.yml` (wake check) |
| `PROD_GRAFANA_CLOUD_SA_TOKEN` | prod | Service Account token for Terraform | `grafana-cloud.yml`, `drift-detection.yml` (wake check) |
| `PROD_GRAFANA_CLOUD_TOKEN` | prod | Fallback if SA_TOKEN is empty | `grafana-cloud.yml` |
| `DEV_SM_ACCESS_TOKEN` | dev | Synthetic Monitoring token | `grafana-cloud.yml` |
| `PROD_SM_ACCESS_TOKEN` | prod | Synthetic Monitoring token | `grafana-cloud.yml` |

> **Note:** Grafana instance URLs are `https://vitalikuts.grafana.net` (dev) and `https://dreamseed.grafana.net` (prod).
> These are public, not secrets — hardcoded in `grafana-cloud.yml`.
> Prometheus endpoints are per-region and found in Grafana Cloud → Stack → Prometheus → Remote Write Endpoint.

---

## Better Uptime (heartbeats)

All set in `deploy.yml` and consumed by the respective server scripts.

| Secret | Script |
|--------|--------|
| `BETTERUPTIME_BACKUP_KEY` | `smart_backup.sh` |
| `BETTERUPTIME_GDRIVE_KEY` | `upload_backups_to_gdrive.sh` |
| `BETTERUPTIME_REPORT_DAILY_KEY` | `send_report.sh` (daily) |
| `BETTERUPTIME_REPORT_WEEKLY_KEY` | `send_report.sh` (weekly) |
| `BETTERUPTIME_VERIFY_KEY` | `verify_backups.sh` |
| `BETTERUPTIME_CHECK_SERVICES_KEY` | `check_services.sh` |
| `GOOGLE_ADS_CLIENT_ID` | `google_ads_report.sh` (OAuth client) |
| `GOOGLE_ADS_CLIENT_SECRET` | `google_ads_report.sh` (OAuth client) |
| `GOOGLE_ADS_REFRESH_TOKEN` | `google_ads_report.sh` (one-time consent) |
| `GOOGLE_ADS_DEVELOPER_TOKEN` | `google_ads_report.sh` (API Center) |
| `GOOGLE_ADS_CUSTOMER_ID` | `google_ads_report.sh` |
| `GOOGLE_ADS_LOGIN_CUSTOMER_ID` | `google_ads_report.sh` (MCC only) |

---

## GitHub Posture (optional)

Used only by `github-posture.yml`. Both are optional: the audit still runs
without them, with reduced coverage.

| Secret | Purpose |
|--------|---------|
| `POSTURE_TOKEN` | Fine-grained PAT, read-only: *Secret scanning alerts*, *Dependabot alerts*, *Administration*. Without it those endpoints return 403 and are reported as medium findings. |
| `POSTURE_HEARTBEAT_KEY` | Better Stack heartbeat for the daily audit. Without it the ping step is a no-op (no dead-man's switch). |

---

## Backup

| Item | Notes |
|------|-------|
| Remote | `gdrive-crypt` (AES-256 encrypted) — used instead of plain `gdrive:` for new backups |
| Rclone config | `RCLONE_CONF_BASE64` — base64-encoded rclone config file |
| Crypt password | `RCLONE_CRYPT_PASSWORD` — password for the `gdrive-crypt` encrypted remote |

The `gdrive-crypt` remote wraps the base `gdrive:` remote with rclone crypt (AES-256). All new backups are pushed to the encrypted remote. The crypt password is consumed by Ansible `rclone_config.yml` during deploy.

---

## Legacy (unused — safe to delete)

| Secret | Notes |
|--------|-------|
| `DEV_AWS_SSH_PUBLIC_KEY` | Not referenced in any workflow (AWS dev uses `VITALI_SSH_PUBLIC_KEY`) |
