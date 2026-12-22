# Environment Variables Guide

How to obtain and use the main variables in `secrets/.env` and `.env.example`. Tuning/version knobs (`*_VERSION`, `*_SERVER_TYPE`, `*_LOCATION`, `MAX_LOG_FILES`) are documented inline in `.env.example`.

> Continuously updated — see [Releases](https://github.com/W1ckedS1ck/DreamSeed/releases) for the changelog.

---

## Cloudflare

Two authentication methods exist:

### API Token (Bearer) — for Ansible/CI

```
CLOUDFLARE_API_TOKEN  →  Authorization: Bearer <token>
```

Where to get: https://dash.cloudflare.com/profile/api-tokens → Create Token

Required permissions: `DNS:Edit`, `Cache Settings Read/Write`, `Zone:Read`, `Account Rulesets Read`.

Used by: `deploy.sh`, Ansible role `ssl`, Terraform.

### Firewall Token (fail2ban edge bans)

```
CLOUDFLARE_FIREWALL_TOKEN  →  Authorization: Bearer <token> (CF API v4)
```

Scoped API token with **`Zone → Firewall Services → Edit`** (zone-scoped to the target's zone). Used by the `security` Ansible role: fail2ban web jails ban offending IPs **at the Cloudflare edge** via the `cloudflare-token` action. Empty value = web jails are log-only (no bans). Zone ID is resolved automatically from the target domain at deploy time.

### Master account (email + Global API Key) — admin/emergency only

**What it is:** `CLOUDFLARE_EMAIL` + `CLOUDFLARE_GLOBAL_KEY` — the account master credential, **equivalent to the account password** (full access to everything: zones, DNS, WAF, tokens, billing-adjacent APIs).

```
CLOUDFLARE_EMAIL      →  X-Auth-Email: <email>
CLOUDFLARE_GLOBAL_KEY →  X-Auth-Key: <key>
```

Where to get: Cloudflare Dashboard → My Profile → API Tokens → "Global API Key" (reveal with account password).

Stored in: `secrets/.env` (ansible-vault). **Never** in CI, workflows, or on servers.

**Security posture:**

- Used **only** to bootstrap/manage *scoped* API tokens (least privilege) — never directly by any code, workflow, or server.
- One leaked Global Key = full Cloudflare account takeover (DNS hijack, domain theft). Treat it like the account password; rotate immediately on any doubt.
- All automation must use scoped Bearer tokens (like `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_FIREWALL_TOKEN`).

**Shell usage (token stays out of argv/ps):**

```bash
# reads keys from the vault, auth via curl --config (never -H in argv)
EMAIL=$(ansible-vault view secrets/.env --vault-password-file ~/.vault_pass_dreamseed | grep '^CLOUDFLARE_EMAIL=' | cut -d= -f2- | tr -d '"')
KEY=$(ansible-vault view secrets/.env --vault-password-file ~/.vault_pass_dreamseed | grep '^CLOUDFLARE_GLOBAL_KEY=' | cut -d= -f2- | tr -d '"')
AUTH="header = \"X-Auth-Email: $EMAIL\"\nheader = \"X-Auth-Key: $KEY\"\nheader = \"Content-Type: application/json\"\n"
curl -s --config <(printf "$AUTH") "https://api.cloudflare.com/client/v4/accounts"
```

**Workflow — master creates a scoped token (the pattern used for the fail2ban firewall token):**

1. Find your **account ID**:

   ```bash
   curl -s --config <(printf "$AUTH") "https://api.cloudflare.com/client/v4/accounts" | jq -r '.result[0].id'
   ```

2. Find the **permission group ID** you need (zone scope = `com.cloudflare.api.account.zone`):

   ```bash
   curl -s --config <(printf "$AUTH") "https://api.cloudflare.com/client/v4/accounts/<ACCOUNT_ID>/tokens/permission_groups?per_page=200" \
     | jq -r '.result[] | select(.name | test("Firewall Services")) | "\(.id)  \(.name)"'
   ```

3. Create a scoped token (zone-level resources only):

   ```bash
   curl -s -X POST --config <(printf "$AUTH") "https://api.cloudflare.com/client/v4/user/tokens" \
     -d '{
       "name": "dreamseed-something (one purpose)",
       "status": "active",
       "policies": [{
         "effect": "allow",
         "resources": {"com.cloudflare.api.account.zone.<ZONE_ID>": "*"},
         "permission_groups": [{"id": "<PERMISSION_GROUP_ID>", "effect": "allow"}]
       }]
     }'
   ```

   The token value is returned **once** — capture it immediately (0600 file), add to `secrets/.env` via `ansible-vault edit`.

4. **To extend a token to more zones** (resources), `PUT /user/tokens/<id>` with the same policy + an extra zone resource. The token *value* does not change.

Known permission group IDs (vitalikuts.online account, zone scope):

| ID | Permission |
|----|-----------|
| `43137f8d07884d3198dc0ee77ca6e79b` | Firewall Services **Write** |
| `4ec32dfcb35641c5bb32d5ef1ab963b4` | Firewall Services Read |
| `c8fed203ed3043cba015a93ad1616f1f` | Zone Read |
| `4755a26eedb94da69e1066d98aa820be` | DNS Write |

**Rotating the Global API Key:** Dashboard → My Profile → API Tokens → Global API Key → Roll. Update `secrets/.env` afterwards.

### Which one to use

| Situation | Use |
|-----------|-----|
| Ansible/CI deploy | `CLOUDFLARE_API_TOKEN` (Bearer) |
| One-off token management | `CLOUDFLARE_GLOBAL_KEY` (X-Auth-Key) |
| Regular admin scripts | Create a dedicated API Token instead |

---

## Grafana Cloud

Two separate stacks exist:

- **prod** — `dreamseed.grafana.net` (org id 1)
- **dev** — `vitalikuts.grafana.net` (org id 2, shared by dev-aws + dev-hetz)

Synthetic Monitoring can watch one or both dev instances. The `[M] Grafana Cloud`
workflow input `dev_instances` accepts `auto` (probe both and monitor whichever
answers), `both`, `dev-aws`, or `dev-hetz`; prod always monitors
`dreamseed.online`. Explicit values keep checks even if that instance is down,
while `auto` only monitors reachable instances. Under the hood the Terraform
module takes a `domains` list and creates one set of checks per domain
(~29.6k checks/mo each, so two domains still fit the free tier). Use
`apply_scope=synthetic-monitoring-only` to update only the SM checks without
touching dashboards.

### Push URL (vmagent)

```
PROD_GRAFANA_CLOUD_URL="https://prometheus-prod-56-prod-us-east-2.grafana.net"
DEV_GRAFANA_CLOUD_URL="https://prometheus-prod-39-prod-eu-north-0.grafana.net"
```

> **Note:** These URLs are per-region and may change if the Grafana Cloud stack is migrated or recreated. Always verify the current URL in Grafana Cloud Portal → Stack → Details → "Prometheus URL".

Where to get: Grafana Cloud Portal → Stack → Details → "Prometheus URL".

**This is the Prometheus remote_write endpoint (regional).** NOT the vanity URL like `dreamseed.grafana.net`. Do NOT append `/api/prom/push` — the Ansible template adds it.

### Username (instance ID)

```
PROD_GRAFANA_CLOUD_USERNAME="3270028"
DEV_GRAFANA_CLOUD_USERNAME="3270040"
```

7-digit numeric Prometheus instance ID, shown next to the URL in the Portal.

### Token types

Two different token types exist. Do not confuse them:

| Prefix | Type | Purpose | Where to get |
|--------|------|---------|-------------|
| `glc_` | Cloud Access Policy (CAP) | vmagent remote_write (metrics push) | Grafana Cloud Portal → "Password / API Key" → scope `metrics:write` |
| `glsa_` | Service Account (SA) | Terraform Grafana provider (dashboards, alerts) | Grafana UI → Administration → Service Accounts → role Admin |

The variables follow this naming:

```
PROD_GRAFANA_CLOUD_TOKEN      → glc_*  (vmagent push)
PROD_GRAFANA_CLOUD_SA_TOKEN   → glsa_* (Terraform)
DEV_GRAFANA_CLOUD_TOKEN       → glc_*  (vmagent push)
DEV_GRAFANA_CLOUD_SA_TOKEN    → glsa_* (Terraform)
```

### Synthetic Monitoring

Optional per-target:

```
PROD_SM_ACCESS_TOKEN
DEV_SM_ACCESS_TOKEN
```

Enable SM once in Grafana Cloud UI (Stack → SM → Enable), then generate an API token with SM scope in the same page.

---

## SSH Keys

```
SSH_PUBLIC_KEY_PATH="$HOME/.ssh/Vitali.pub"
SSH_PRIVATE_KEY_PATH="$HOME/.ssh/Vitali.pem"
```

These point to local files, not stored in secrets. The deploy key (`SSH_PRIVATE_KEY_PATH`) is always included in cloud-init.

Additional public keys go into `ADDITIONAL_SSH_KEYS` (one per line, as a single string) and are injected into all servers.

GitHub Actions receives the private key via `SSH_PRIVATE_KEY` secret.

---

## Better Stack (heartbeats)

Each backup/upload/report script pings a unique heartbeat URL on success:

| Variable | Script |
|----------|--------|
| `BETTERUPTIME_BACKUP_KEY` | `smart_backup.sh` |
| `BETTERUPTIME_GDRIVE_KEY` | `upload_backups_to_gdrive.sh` |
| `BETTERUPTIME_REPORT_DAILY_KEY` | `send_report.sh daily` |
| `BETTERUPTIME_REPORT_WEEKLY_KEY` | `send_report.sh weekly` |
| `BETTERUPTIME_VERIFY_KEY` | `verify_backups.sh` |
| `BETTERUPTIME_CHECK_SERVICES_KEY` | `check_services.sh` |

### Google Ads (read-only, daily report)

| Variable | Script |
|----------|--------|
| `GOOGLE_ADS_CLIENT_ID` / `GOOGLE_ADS_CLIENT_SECRET` | `google_ads_report.sh` (OAuth client, Desktop type) |
| `GOOGLE_ADS_REFRESH_TOKEN` | `google_ads_report.sh` (one-time consent, scope `adwords`) |
| `GOOGLE_ADS_DEVELOPER_TOKEN` | `google_ads_report.sh` (Google Ads → API Center) |
| `GOOGLE_ADS_CUSTOMER_ID` / `GOOGLE_ADS_LOGIN_CUSTOMER_ID` | `google_ads_report.sh` (digits only; MCC ID only when accessed via MCC) |

The report block is skipped while these are empty. Developer token needs Basic access to be used on real accounts.

Where to get: https://uptime.betterstack.com → Heartbeats → create → copy the UUID at the end of the URL.

---

## Frontend Observability (Faro RUM)

GitHub Variables (not secrets): `FARO_COLLECTOR_URL` and `FARO_COLLECTOR_URL_PROD` (selected for `prod*` targets; written to `.env` as `FARO_COLLECTOR_URL` / `PROD_FARO_COLLECTOR_URL`). `FARO_APP_NAME` needs no setup — auto-derived from the domain in `group_vars/all.yml`.

| Variable | Value (dev) | Value (prod) |
|----------|------------|-------------|
| `FARO_COLLECTOR_URL` | `https://faro-collector-prod-eu-north-0.grafana.net/collect/<app_id>` | `https://faro-collector-prod-us-east-2.grafana.net/collect/<app_id>` |
| `FARO_APP_NAME` | *(auto = domain)* | *(auto = domain)* |

The dev stack uses one shared Faro app — `DreamSeed (dev)` — for `aws`,
`hetz`, and `test` instances; its CORS origins must list all of them. Grafana
does not allow renaming a Faro app after it has received data, so changing the
display name requires creating a new app and updating `FARO_COLLECTOR_URL`. The
SDK `app.name` (`FARO_APP_NAME`) still distinguishes instances via
`service.name`.

---

## Rclone Crypt (backup encryption)

Password for the rclone crypt remote, used for AES-256 encryption of backups at rest.

```
RCLONE_CRYPT_PASSWORD
```

Stored in `secrets/.env` and GitHub Secrets. Without it, encrypted backups on Google Drive cannot be decrypted.

---

## Redis

Redis is used by MODX for session storage and caching. Configured in `ansible-roles/redis`.

```
REDIS_PASSWORD=<password>
```

Defaults to empty (no auth) if not set. Stored in `secrets/.env`.

## Fail2ban web-jail whitelist (per target)

```
FAIL2BAN_IGNOREIP_DEV_AWS="93.125.0.0/16 178.125.0.0/16"
FAIL2BAN_IGNOREIP_PROD_HETZ=""        # empty by default
FAIL2BAN_IGNOREIP="..."               # generic fallback for any target
```

Space-separated IPs/CIDRs that the web jails (modx-admin, dreamseed-botsearch,
dreamseed-bad-request) never ban — for developers / AI agents behind dynamic
ISP addresses who would otherwise get Cloudflare-edge-banned during normal
manager work. sshd is NOT whitelisted. Stored in `secrets/.env`; picked up by
`lib/gen_vars.py` → `fail2ban_ignoreip` extra var.

## Grafana Cloud Logs (Loki)

Set per-target as GitHub Variables (not secrets):

| Variable | Value (dev) | Value (prod) |
|----------|------------|-------------|
| `LOKI_URL` | `https://logs-prod-025.grafana.net/loki/api/v1/push` | `https://logs-prod-036.grafana.net/loki/api/v1/push` |
| `LOKI_USERNAME` | `1630695` | `1630689` |

Password is the same Access Policy token as vmagent (`grafana_cloud_token`).

**Per-target wiring:** `setup-env` picks `LOKI_URL_PROD`/`LOKI_USERNAME_PROD` on `prod*`
targets (fallback: shared `LOKI_*`), so promtail always ships to its own stack's tenant.
Local runs get the same via `PROD_LOKI_URL`/`PROD_LOKI_USERNAME` overrides in
`lib/preflight.sh`. Historical note: before Aug 2026 prod had no `_PROD` vars and
promtail shipped (401-looped) into the dev tenant — keep the pairs in sync with the
datasource settings of each stack.

---

## Hetzner Cloud

| Variable | Notes |
|----------|-------|
| `HCLOUD_TOKEN` | Hetzner Cloud API token — primary name for `dev-hetz`. On `prod-hetz` the prefixed `PROD_HETZ_HCLOUD_TOKEN` wins, with unprefixed `HCLOUD_TOKEN` as backward-compat fallback (`apply_target_vars` / `lib/env.sh`). |

---

## Legacy

The following variables are no longer used but kept for reference:

| Variable | Notes |
|----------|-------|
| `HEALTHCHECKS_API_KEY` | Migrated to Better Stack |
| `HEALTHCHECK_BACKUP_UUID` | Migrated |
| `HEALTHCHECK_GDRIVE_UUID` | Migrated |
| `HEALTHCHECK_REPORT_DAILY_UUID` | Migrated |
| `HEALTHCHECK_REPORT_WEEKLY_UUID` | Migrated |
