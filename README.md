# 🌱 DreamSeed

![CI](https://github.com/W1ckedS1ck/DreamSeed/actions/workflows/ci.yml/badge.svg)
![Deploy](https://github.com/W1ckedS1ck/DreamSeed/actions/workflows/deploy.yml/badge.svg)
![Restore Test](https://github.com/W1ckedS1ck/DreamSeed/actions/workflows/test-restore.yml/badge.svg)
![Rollback](https://github.com/W1ckedS1ck/DreamSeed/actions/workflows/rollback.yml/badge.svg)
[![Better Stack](https://uptime.betterstack.com/status-badges/v1/monitor/2e2g1.svg)](https://status.dreamseed.online)
![Last Commit](https://img.shields.io/github/last-commit/W1ckedS1ck/DreamSeed/main)
[![Discussions](https://img.shields.io/github/discussions/W1ckedS1ck/DreamSeed)](https://github.com/W1ckedS1ck/DreamSeed/discussions)
![Contributors](https://img.shields.io/github/contributors/W1ckedS1ck/DreamSeed)

![Terraform](https://img.shields.io/badge/Terraform-1.17-7B42BC?logo=terraform)
![Ansible](https://img.shields.io/badge/Ansible--core-2.22-EE0000?logo=ansible)
![AWS](https://img.shields.io/badge/AWS-EC2-FF9900?logo=amazonwebservices)
![Hetzner](https://img.shields.io/badge/Hetzner-Cloud-D50C2D?logo=hetzner)
![Grafana](https://img.shields.io/badge/Grafana-13.x-F46800?logo=grafana)
![Cloudflare](https://img.shields.io/badge/Cloudflare-WAF%2BCache-F38020?logo=cloudflare)
![Renovate](https://img.shields.io/badge/Renovate-enabled-1A1F6C?logo=renovate)
[![OpenSSF Scorecard](https://img.shields.io/ossf-scorecard/github.com/W1ckedS1ck/DreamSeed?label=OpenSSF%20Scorecard)](https://scorecard.dev/viewer/?uri=github.com/W1ckedS1ck/DreamSeed)
[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/16449/badge)](https://www.bestpractices.dev/projects/16449)
![Posture](https://github.com/W1ckedS1ck/DreamSeed/actions/workflows/github-posture.yml/badge.svg)

> **Production infrastructure powering a global social experiment — `dreamseed.online`**
> Built by the Co-founder & CTO. From empty cloud accounts to a monitored, hardened, multi-cloud platform with tested disaster recovery. Single command, ~8–10 min.
>
> 📖 **Documentation**: [Wiki](https://github.com/W1ckedS1ck/DreamSeed/wiki) — architecture, runbook, operations guide, and more
> 📐 **Decisions**: [ADRs](docs/adr/README.md) — the "why" behind the infrastructure · 🔒 [Security policy](.github/SECURITY.md) · 🤝 [Code of Conduct](CODE_OF_CONDUCT.md)
>
> 🗓 Continuously updated — see [Releases](https://github.com/W1ckedS1ck/DreamSeed/releases) for the changelog

---

## 📑 Table of Contents

- [About the Product](#-about-the-product)
- [Quick Start](#-quick-start)
- [By the Numbers](#-by-the-numbers)
- [Global Observability](#-global-observability)
- [My Role](#-my-role)
- [Tech Stack](#-tech-stack)
- [Architecture at a Glance](#-architecture-at-a-glance)
- [Deploy Commands](#-deploy-commands)
- [Project Layout](#-project-layout)
- [Infrastructure Highlights](#-infrastructure-highlights)
- [Key Engineering Decisions](#-key-engineering-decisions)
- [Live Environments](#-live-environments)

---

## 🌍 About the Product

**DreamSeed** ([dreamseed.online](https://dreamseed.online)) is a live global social experiment — *"The Dreamers"*. Participants take a **Wheel of Life** self-assessment, choose a virtual bonsai tree symbolising their dream, and pay $2.99 as a personal pledge to pursue it. Trees are placed on a live world map, building a global dataset.

**This repo contains ALL infrastructure** behind a production website serving real users with real payments, real accounts, and real data. Not a demo. Not a side project. Live at `dreamseed.online`.

---

## ⚡ Quick Start

```bash
# 0. First time on a machine? install the toolchain first — see docs/prerequisites.md
#    (or run: bash scripts/lint.sh --list — prints what is missing and how to install it)

# 1. Check everything lints clean (2 min)
./deploy.sh --lint

# 2. Dry-run a deploy (no changes made)
./deploy.sh dev-hetz -n --dry-run

# 3. Deploy a fresh dev server on Hetzner (Nginx) — via GitHub Actions
gh workflow run deploy.yml --ref dev -f environment=dev-hetz -f action=deploy -f web_server=nginx

# 4. Destroy it (typed confirmation, also via Actions)
gh workflow run deploy.yml --ref dev -f environment=dev-hetz -f action=destroy -f confirm="destroy dev-hetz"
```

> 🛡️ **All real deploys and destroys go through GitHub Actions.** Prod targets (`prod` / `prod-hetz`) additionally wait for the `production` environment approval and require a typed confirmation. Locally, `deploy.sh` is only for lint, dry-run, log tailing and single-playbook debug. Full reference below in [Deploy Commands](#-deploy-commands).

---

## 📊 By the Numbers

| Metric | Value |
|--------|-------|
| Deploy time | ~8-10 min (zero to live, either cloud) |
| Recovery time (RTO) | <5 min (tested `RESTORE_ALL.sh --auto-latest`) |
| Backup frequency (RPO) | hourly local (5/15, map tiles 3) → hourly Google Drive (10/100, map tiles 3) |
| Uptime coverage | 28 Grafana alert rules + 6 Better Stack monitors + 6 server cron heartbeats + 1 posture heartbeat → Telegram |
| CI checks per push | 13 jobs (11 on PRs + 2 push-only), 11 required for merge (lint → security → validate) |
| Repo-side posture | 8 checks daily → Telegram, only new/resolved findings |
| Security | Hardened Ubuntu 24.04 — SSH hardening, 6 fail2ban jails (edge bans via Cloudflare API), sysctl/PAM hardening |

---

## 🌍 Global Observability

**Two independent watchdog layers** monitor the site from **4 continents / 9 probe locations** — nothing is left to a single vantage point, and no single provider's outage blinds us.

| Layer | Probes / regions | Frequency | Checks | Coverage |
|-------|------------------|-----------|--------|----------|
| **Grafana Cloud Synthetic Monitoring** | 5 probes — NorthCalifornia, Ohio, Montreal, **London, Singapore** | HTTP **10 min** · MultiHTTP/Grafana **30 min** · SSL **60 min** | HTTP main, MultiHTTP user-flow, Grafana, SSL | 3 continents (NA · EU · Asia) |
| **Better Stack** (external) | 4 regions — EU · US · Asia · Australia | every 3 min (admin 5 min) | Main site (+keyword), admin `/manager/`, Grafana, bot `/bot-health`, product `/catalog/bamboo`, registration | 4 continents |
| **Grafana on-server** (local) | 127.0.0.1 | 15s scrape / 1m site check | 28 alert rules → Telegram | survives only if server lives |
| **Better Stack heartbeats** | 6 server cron + 1 posture (GitHub Actions) | 5m – 7d | backup, upload, reports, verify, check-services, posture | dead-man switch |

> 🌐 The **cloud-hosted** layers (SM + Better Stack) keep watch even if the server dies — real multi-region resilience, not just redundancy for show.

---

## 🔧 My Role

I own **everything below the application layer** — provisioning, configuration, SSL, monitoring, backups, security, CI/CD, disaster recovery. The developer builds features; I make sure they reach the world.

### What I Built

- **Multi-cloud provisioning** — Terraform modules for AWS EC2 and Hetzner Cloud from a single `deploy.sh` command
- **Server automation** — 17 idempotent Ansible roles across 9 playbooks (01-base → 02-web → 03-db → 09-pro → 04-security → 05-monitor → 06-backup → 08-promtail → 07-grafana)
- **Observability** — VictoriaMetrics + Promtail + Grafana stack with 28 alert rules covering system, database, web server, site health, backup, security, and monitoring pipeline → Telegram. Grafana Cloud remote write via vmagent for hosted metrics + Faro RUM for real user monitoring + Loki for centralized logs. External watchdog via Better Stack: 6 HTTP monitors + 6 server cron heartbeats + 1 posture heartbeat → Telegram. All provisioned automatically, no manual setup
- **Backup & DR** — hourly MariaDB + file backups to Google Drive via rclone, AES-256 encrypted with rclone crypt (`gdrive-crypt:` remote), 5/15 project/DB + 3 map-tiles version rotation, one-command `RESTORE_ALL.sh` for disaster recovery. RTO <5 min, RPO ≤1 hour
- **CI/CD** — 13 GitHub Actions jobs (11 on PRs; Deploy Check and CI Summary are push-only; 11 required for merge): ShellCheck (+ bats), ansible-lint, Terraform checks (lint+validate+fmt), Checkov, Trivy, gitleaks, actionlint, YAML lint, zizmor, pre-commit, .env parser contract, Deploy Check, CI Summary. Plus deploy, restore-test, drift-detection, rollback, grafana-cloud, health-check, terraform-apply, chatops-deploy, docs, scorecard, github-posture and gcp-instance workflows
- **Security** — SSH hardening, fail2ban with custom MODX admin login filter, Ansible Vault for secrets, Gitleaks on every push, cloud-native firewalls
- **Production safety** — GitHub `production` environment approval gate on prod deploy/destroy/rollback/terraform-apply; destroy requires typing `destroy <target>` as the workflow confirmation input

---

## 🧰 Tech Stack

| Layer | Tools |
|---|---|
| **Infrastructure** | Terraform · Terraform Cloud (remote state) · AWS EC2 · Hetzner Cloud · Cloudflare (CDN / DDoS / SSL) |
| **Configuration** | Ansible (17 custom roles) |
| **Platform** | MODX CMS · Nginx / Apache · PHP 8.3 · MariaDB · Redis |
| **SSL** | Cloudflare proxy (Full SSL) · Let's Encrypt origin cert (certbot) · self-signed fallback |
| **Monitoring** | VictoriaMetrics · Grafana · vmagent → Grafana Cloud · Promtail → Loki · Faro RUM (real user monitoring) · Node/Nginx/MySQL/Redis exporters · 28 alert rules → Telegram · Better Stack (6 HTTP monitors + 6 server cron heartbeats + 1 posture heartbeat + status page) |
| **Backups** | Custom Bash scripts · rclone → Google Drive · versioned retention |
| **Security** | Fail2ban + custom MODX filter · SSH hardening · Ansible Vault · Gitleaks · Trivy |
| **CI/CD** | GitHub Actions (13 workflows) · ShellCheck · ruff · bats · ansible-lint · Terraform checks · Checkov · Trivy · gitleaks · actionlint · pre-commit |

---

## 🏛 Architecture at a Glance

```mermaid
flowchart LR
    CLI[./deploy.sh] --> TF[Terraform]
    CLI --> ANS[Ansible — 9 playbooks]
    TF -->|provision| SRV[(Server<br/>AWS EC2 / Hetzner)]
    ANS -->|configure via SSH| SRV
    SRV --> CF[Cloudflare CDN + WAF]
    CF --> SITE["🌐 dreamseed.online"]
    SRV --> OBS[Grafana + VictoriaMetrics<br/>28 alert rules → Telegram]
    SRV --> BCK[Backups → Google Drive<br/>rclone crypt AES-256]
```

Terraform provisions the cloud resources (EC2 or Hetzner server, firewall, IP). Ansible configures everything on the OS — packages, web server, database, SSL, monitoring stack, backup cron, Grafana dashboards, and security hardening. `deploy.sh` orchestrates both with SSH retry logic, cloud-init validation, parallel Ansible execution, and timestamped logs.

---

## 🚀 Deploy Commands

**Deploys and destroys run only via GitHub Actions** — `deploy.sh` locally is for lint, dry-run, logs and single-playbook debug:

```bash
# Deploy — prod targets wait for the production environment approval
gh workflow run deploy.yml --ref main -f environment=prod-hetz -f action=deploy -f web_server=nginx -f mode=parallel

# Destroy — typed confirmation + environment approval
gh workflow run deploy.yml --ref main -f environment=prod-hetz -f action=destroy -f confirm="destroy prod-hetz"

# Dev targets dispatch from the dev branch (guard_source_ref)
gh workflow run deploy.yml --ref dev -f environment=dev-hetz -f action=deploy -f web_server=nginx

# Or the web UI: Actions → Deploy → Run workflow
```

**Local — lint / dry-run / debug only:**

```bash
# Dry run (parses env, validates playbooks/terraform — no changes)
./deploy.sh prod -n --dry-run

# Lint everything · tail the latest deploy log (or terraform log with --logs tf)
./deploy.sh --lint
./deploy.sh --logs
```

Any prod destroy requires typing the literal phrase **`destroy <target>`** as the workflow `confirm` input plus the manual environment approval.

---

## 📂 Project Layout

```
DreamSeed/
├── deploy.sh               # Main orchestrator (~150 lines + 13 modular lib files)
├── lib/                    # Deploy modules: cli, env, helpers, preflight, terraform,
│   │                       # ansible, stages, provision, wait, inventory, playbooks,
│   │                       # post, gen_vars.py
├── .github/
│   ├── actions/            # 9 composite actions: setup-* (terraform/ansible/
│   │   │                   # secrets/env), install-pinned-binary, chatops,
│   │   │                   # mask-secrets, scrub-log, capture-screenshot
│   ├── scripts/            # test-restored-server.sh (post-restore suite), db_content_hash.sh
│   ├── ISSUE_TEMPLATE/     # bug / feature / docs issue forms
│   ├── PULL_REQUEST_TEMPLATE.md
│   └── workflows/          # 13 workflows (see CI/CD section)
├── terraform/
│   ├── aws/                # EC2 + Elastic IP + Security Group
│   ├── hetzner/            # Cloud server + firewall + primary IP
│   ├── cloudflare/         # WAF Managed Ruleset + Cache rules (Cloudflare provider)
│   ├── grafana/            # Grafana Cloud dashboards + Synthetic Monitoring
│   └── gcp/                # Standalone GCP dev stand (Terraform-only, see docs/gcp-sidecar.md)
├── ansible/
│   ├── playbook-01-base.yml       # OS packages, swap, PHP
│   ├── playbook-02-web.yml        # Nginx/Apache + PHP + SSL
│   ├── playbook-03-db.yml         # MariaDB + restore logic
│   ├── playbook-04-security.yml   # Hardening (fail2ban, SSH)
│   ├── playbook-05-monitor.yml    # VictoriaMetrics + exporters
│   ├── playbook-06-backup.yml     # Backup cron + Telegram bot
│   ├── playbook-07-grafana.yml    # Grafana dashboards + alerts
│   ├── playbook-08-promtail.yml   # Promtail log shipping (Loki)
│   └── playbook-09-pro.yml        # Ubuntu Pro (ESM) attachment
├── ansible-roles/          # 17 reusable roles (nginx, mariadb, ssl, redis, …)
├── scripts/                # Backup, restore, Telegram bot, health checks
├── tests/                  # unit/ (pytest), bats/ (shell), env/ (.env parser contract)
├── docs/                   # Architecture, runbook, operations guide, linters, secrets ref
├── secrets/                # gitignored: .env (ansible-vault), rclone.conf, tfstate-backup/, ssl/
├── ruff.toml               # Python lint + format config (explicit rule set)
├── .tflint.hcl             # Terraform linter config (root, drives all providers)
├── .gitleaks-local.toml    # Working-tree secret scan (CI history scan stays strict)
├── CODE_OF_CONDUCT.md      # Contributor Covenant 3.0
└── renovate.json           # Automated dependency update config
```

---

## ✨ Infrastructure Highlights

### 🎛️ Multi-Cloud, Single Command

Same deployment command provisions fresh infrastructure on **AWS** or **Hetzner** — each with its own Terraform module, unified Ansible layer. Zero playbook changes between clouds. The deployer doesn't care which cloud runs underneath.

### 🔐 Secure by Default

- SSH: no passwords, no root, no agent forwarding, MaxAuthTries 3, LogLevel VERBOSE
- Fail2ban with **custom MODX admin login filter** — bans brute-force on `/connectors/index.php` **at the Cloudflare edge** (site is behind CF, so the firewall never sees attacker IPs)
- Fail2ban with **custom vulnerability scanner filter** (dreamseed-botsearch) — 2 hits → 12h edge ban
- Fail2ban with **custom bad-request filter** (dreamseed-bad-request) — HTTP 400 → 6 hits → 1h edge ban
- Secrets encrypted with Ansible Vault at rest; `gitleaks` scans every push
- Cloud-native firewalls (AWS SG / Hetzner Firewall) — ports 22 (world), 80/443 restricted to Cloudflare edge ranges
- Full sysctl hardening (ICMP redirects, martian logging, core dumps disabled)

### 📊 Full Observability — Auto-Provisioned

Grafana dashboards, datasources, **and 28 alert rules** deployed automatically — no manual clicking. When a new server spins up, monitoring comes with it:

**Internal (Grafana + VictoriaMetrics on-server):**

- **Node Exporter** (`:9100`) — CPU, RAM, Disk, network
- **Nginx Prometheus Exporter** (`:9113`) / **Apache Exporter** (`:9117`) — web server health
- **MySQLd Exporter** (`:9104`) — queries, connections, replication
- **VictoriaMetrics** (`:8428`) — 3-month retention, 15s scrape interval
- **Grafana** (`:3000`) — 6 provisioned dashboards on Nginx (5 on Apache), 28 alert rules → Telegram
- **check_site.sh** (systemd timer, every 1m) — pushes `site_up`, `php_fpm_up`, `modx_core_ok`, `victoria_up`

**Grafana Cloud (hosted telemetry):**

- **vmagent** (`:8429`) — VictoriaMetrics agent, scrapes on-server exporters and remote-writes to Grafana Cloud
- **Promtail** (`:9080`) — log agent, ships nginx + php-fpm + syslog to Loki (Grafana Cloud)
- **Faro RUM** — real user monitoring: Core Web Vitals (LCP/CLS/INP), JS errors, sessions by browser/country. Injected via nginx `sub_filter`, proxied through same domain to avoid adblockers
- **Grafana Cloud dashboards** — 5 community dashboards provisioned via Terraform (Node Exporter 1860, MySQL 7362, Redis 763, Nginx 17452, VictoriaMetrics 10229)
- **Synthetic Monitoring** — 🌍 **multi-region**: HTTP main every 10 min from **5 global probes** (US, Canada, Europe, Asia), MultiHTTP user-flow and Grafana endpoint every 30 min, SSL hourly from 3 probes

**External (Better Stack cloud-hosted):**

- **6 HTTP monitors** — main site (HTTP 200 + keyword "Garden of Dreamers"), admin panel (`/manager/`), Grafana (`/grafana`), Telegram bot health (`/bot-health`), product page (`/catalog/bamboo`), registration page (`/personal-account/registration`) — every monitor checked from **4 global regions** (EU, US, Asia, Australia) at 3min interval (admin at 5min)
- **6 server cron heartbeats** — backup (1h/5m), gdrive-upload (1h/5m), report-daily (24h/30m), report-weekly (7d/1h), verify-backups (24h/10m), check-services (5min/5m) — plus **1 posture heartbeat** (GitHub Actions, daily)
- **Public status page** — `status.dreamseed.online` with live uptime history, automatic incident reports, and an RSS feed (`/feed.rss`)
- **Telegram alerts** via separate webhooks for incident start and resolve

### 💾 Real Backups, Tested Restores

- **Local:** hourly project (hash-checked, skip if unchanged) + DB dump (always), rotated 5/15 versions
- **Cloud:** hourly upload to Google Drive via rclone, rotated 10 project + 100 DB versions
- **Restore:** `RESTORE_ALL.sh --auto-latest` — downloads latest backup from GDrive, extracts, restores DB, clears cache, restarts services. **Full CI verification every week** (`test-restore.yml`)
- **Telegram bot** (`telegram-bot.service`) — check `/status` or `/backups` anytime
- **Alerts:** hourly backup failure → Telegram. No cron for 2h → Grafana alert → Telegram

### 🧪 CI/CD Pipeline — 13 Workflows + Renovate

| Workflow | Trigger |
|----------|---------|
| **CI** — 13 jobs (11 on PRs — Deploy Check and CI Summary are push-only), 11 required | Every PR + push to main/dev |
| **Deploy** — single-click deploy | Manual dispatch (all targets, prod requires approval) |
| **Restore Test** — full backup/restore drill | Weekly Monday 10:00 UTC + manual |
| **Drift Detection** — terraform plan on 5 targets | Daily 07:05 UTC |
| **Rollback** — emergency restore | Manual with prod confirmation |
| **Grafana Cloud** — dashboard provisioning | Manual dispatch (prod requires approval) |
| **Health Check** — weekly server update | Weekly Monday + manual |
| **TF: Infra + Cloudflare** — terraform apply (infra + WAF/cache rulesets) | Manual dispatch (prod requires approval) |
| **ChatOps Deploy** — `/deploy` `/destroy` via issue comments | Issue comment |
| **Docs** — Pages site + wiki sync | Push to main + manual |
| **GitHub Posture** — repo security + ruleset drift → Telegram | Daily 06:17 UTC + manual |
| **OpenSSF Scorecard** — supply-chain score → SARIF + badge | Weekly Monday 05:37 UTC, on branch-protection change, push to main |
| **GCP Instance** — Terraform-only dev stand (apply / destroy) | Push to `dev` touching `terraform/gcp/**`, the workflow or `.github/gcp-apply` with `[gcp-apply]` in the HEAD commit message; manual dispatch from `main` |

CI (13 jobs, 11 required for merge; Deploy Check and CI Summary are push-only): ShellCheck · ansible-lint · **Terraform** (tflint+validate+fmt) · **Checkov** · **Trivy** · **gitleaks** · **actionlint** · YAML lint · zizmor · pre-commit · .env parser contract. Dependencies: **Renovate** (auto-PRs).

**GitHub Posture** is the repo-side twin of the server monitoring: a read-only daily audit of open secret/Dependabot/code-scanning alerts, security switches, ruleset drift against both `ci.yml` and the committed `.github/rulesets/protect-main.json`, and Actions hardening. Telegram receives only **new or resolved** findings (the previous run is cached), so a known backlog does not re-alert every day; the full report always lands in the job summary and as an artifact. See [docs/github-posture.md](docs/github-posture.md).

### 🛑 Production Safeguards

- **Branch protection (ruleset `Protect Main`)** — all changes land via PR: 11 CI checks required, **squash-only** merge, linear history, no direct push / force-push (even for the owner)
- **Deploy:** GitHub `production` environment approval gate on every prod run (manual approve step)
- **Destroy:** typed `destroy <target>` confirmation input + the same approval gate
- **Rollback:** requires typing `rollback <environment>` (e.g. `rollback prod-hetz`) in the workflow input
- **Prod infra mutations** (deploy / `terraform apply` / Grafana Cloud) require environment approval in GitHub Actions; the weekly security update runs without the gate by design (it skips while a deploy is in progress)
- **Terraform Cloud** isolates state files per environment
- **CI enforces** lint, security scan, secret scan, and terraform validation before any merge

---

## 🔍 Key Engineering Decisions

- **Idempotent Ansible roles** — every playbook re-runs safely; updates config without breaking live services
- **Cloudflare-first SSL** — all environments behind Cloudflare proxy (Full SSL mode); origin cert from **Let's Encrypt via certbot** (primary), local backup restore (fallback), self-signed only as last resort. LE rate limits are avoided by backing up `renewal/` along with the live cert on destroy, so a re-deployed box re-uses its cert instead of re-issuing.
- **VictoriaMetrics over Prometheus** — single binary, no dependencies, lower memory footprint on t3.small/cx23. Same PromQL, simpler ops
- **Ansible Vault for secrets** — not GitHub Secrets or AWS Secrets Manager. Secrets are versioned with code, encrypted at rest, decrypted at deploy time. CI has the vault password, prod doesn't need it
- **No Docker** — MODX is a traditional PHP CMS, containerization adds complexity without benefit here. Ansible handles idempotent provisioning natively
- **RESTORE_ALL.sh with rollback detection** — compares `modx_site_content.editedon` timestamps before and after restore, warns if restored data is older than current. Critical for real-world DR where a restore might overwrite recent data

---

## 📸 Live Environments

| Target | Provider | Domain | Stack |
|--------|----------|--------|-------|
| `prod` | `AWS` | [dreamseed.online](https://dreamseed.online) | **Dormant** — kept in Terraform state, not deployed (live domain runs on `prod-hetz`) |
| `prod-hetz` | `Hetzner` | [dreamseed.online](https://dreamseed.online) | Nginx/Apache + PHP 8.3 + MariaDB |
| `dev-aws` | `AWS` | [aws.vitalikuts.online](https://aws.vitalikuts.online) | Nginx/Apache + PHP 8.3 + MariaDB |
| `dev-hetz` | `Hetzner` | [hetz.vitalikuts.online](https://hetz.vitalikuts.online) | Nginx/Apache + PHP 8.3 + MariaDB |
| `test` | `Hetzner` | [test.vitalikuts.online](https://test.vitalikuts.online) | `test-restore.yml` — weekly full backup/restore drill |

> ⚠️ AWS targets are currently dormant: the AWS credential pairs have expired.
> Live production runs on `prod-hetz`; AWS deploy/drift/apply stay unavailable
> until access is restored (planned: GitHub OIDC).

All environments are fully monitored, backed up, and behind Cloudflare proxy (except `test` — ephemeral, destroyed after each run).

---

<!-- markdownlint-disable MD033 -->
<p align="center">
Infrastructure engineered by <a href="https://github.com/W1ckedS1ck">Vitali Kuts</a> · DreamSeed — <em>A promise to follow your dream</em>
</p>
<!-- markdownlint-enable MD033 -->
