# GCP sidecar — test stand and DR rehearsal target

A single VM at a third provider, Terraform-only (`terraform/gcp/`), created and destroyed from the
`[M] GCP Instance` workflow. It is **not an environment**: there is no `deploy.sh` target, no DNS
record it owns, and nothing in CI deploys to it automatically (ADR-009).

Two jobs it does cover:

1. **Out-of-band probing.** A cheap host that is not Cloudflare and not Hetzner can answer "is the
   site up" from a different network than the one that runs it.
2. **Restore rehearsal on another provider.** The weekly `test-restore` drill rebuilds a Hetzner
   server; this box is the only place where a restore onto another provider has been executed —
   once, on 2026-12-02 (not a scheduled drill; ADR-009).

It doubles as a throwaway stand for testing a new OS release against the real playbooks.

## Cost

| Preset | What you get | Bill |
|---|---|---|
| `paid` (default) | e2-medium (2 vCPU / 4 GB), 40 GB pd-balanced, public IPv4 | ~$38/month from the trial credit |
| `free` | e2-micro (2 shared vCPU / 1 GB), 30 GB pd-standard, **no IPv4**, free external IPv6 | $0, ~1 GB of egress/month |

The switch is one flag (`free_tier`) — `paid` in the workflow is `preset=paid`, free is
`preset=free` or the (currently unset) repo variable `GCP_PRESET=free`. The only GCP variable
actually defined in the repository is `GCP_IMAGE`; `GCP_PRESET` and `GCP_NAME` are undefined and
fall back to `paid` and `dreamseed-gcp` respectively (`.github/workflows/gcp-instance.yml:65-67`).

## Running it

```bash
# 1a. create / update from main (the workflow is on the default branch)
gh workflow run gcp-instance.yml --ref main -f action=apply -f preset=paid

# 1b. or from dev: the push must BOTH touch a watched path AND carry the marker
#     in the HEAD commit message. Watched paths: terraform/gcp/**, the workflow
#     itself, or .github/gcp-apply. A bare empty commit alone does NOT fire it.
printf '%s\n' "$(date -u +%FT%TZ)" >> .github/gcp-apply   # tracked marker — content must change
git add .github/gcp-apply
git commit -m "ci(gcp): apply [gcp-apply]"
gh run list --workflow=gcp-instance.yml --limit 1          # the run summary prints the IP

# 2. inventory — one host, the name the playbooks expect
cat > /tmp/hosts-dev-gcp.yml <<'EOF'
all:
  hosts:
    dreamseed:
      ansible_host: "<ip from the run summary>"
      ansible_user: ubuntu
      ansible_ssh_private_key_file: "~/.ssh/Vitali.pem"
      ansible_ssh_common_args: "-o StrictHostKeyChecking=accept-new"
      server_ip: "<same ip>"
EOF

# 3. secrets: the vaulted env, decrypted to a scratch copy
ansible-vault view --vault-password-file ~/.vault_pass_dreamseed secrets/.env > /tmp/ds.env

# 4. the app stack, by hand (there is no deploy.sh target by design)
cd ansible
set -a; . /tmp/ds.env; set +a
export DEPLOY_DOMAIN=gcp.vitalikuts.online
ANSIBLE_FACT_CACHING=memory ansible-playbook -i /tmp/hosts-dev-gcp.yml playbook-01-base.yml
ANSIBLE_FACT_CACHING=memory ansible-playbook -i /tmp/hosts-dev-gcp.yml playbook-02-web.yml \
  -e php_version=8.5 --skip-tags ssl
ANSIBLE_FACT_CACHING=memory ansible-playbook -i /tmp/hosts-dev-gcp.yml playbook-03-db.yml \
  -e php_version=8.5 --skip-tags restore
```

The push trigger is exact: the commit must land on `dev`, touch `terraform/gcp/**`,
`.github/workflows/gcp-instance.yml` or `.github/gcp-apply`, **and** its HEAD commit message must
contain `[gcp-apply]`. A bare `--allow-empty` commit touches none of those paths, so it does not
start a run. Push runs always apply; `destroy` is only available through `workflow_dispatch`.

`ANSIBLE_FACT_CACHING=memory` is not optional: the fact cache is keyed by host name, the host is
called `dreamseed` in every inventory, and a cached `php_version` from Hetzner would silently
configure the wrong PHP tree here.

`--skip-tags ssl` keeps certbot out of the run (a stand without a DNS record cannot pass HTTP-01),
and `--skip-tags restore` keeps production data out. `playbook-03-db.yml` includes `restore`,
which pulls the newest backup from
`gdrive-crypt:DreamSeed/backups/` and therefore puts production project files and a production DB
dump on the GCP project. That is the same design as dev-hetz (ADR-003 / ADR-015), but it is a third account
with access to that data; decide explicitly before running it.

## What was verified (2026-12-02)

One-off verification, not a scheduled rehearsal: Ubuntu 26.04.1 from the `ubuntu-2604-lts-amd64`
image, MODX restored from that day's backup (the routine procedure above deliberately uses
`--skip-tags restore`):

| Check | Result |
|---|---|
| `playbook-01-base` | ok=28 changed=16 failed=0 |
| `playbook-02-web` (`--skip-tags ssl`) | ok=40 changed=24 failed=0 |
| `playbook-03-db` (`restore` included) | ok=18 changed=10 failed=0 |
| `GET /` | 200, 252 KB |
| `GET /manager/` | 200 |
| `GET /connectors/` | 401 (auth required) |
| `GET /assets/` | 403 (listing closed) |
| `modx_db` | 127 tables |
| `nginx -t`, `systemctl --failed` | ok, 0 |
| Let's Encrypt (`ssl` role, DNS-01 via Cloudflare) | issued, 89 days |

Versions on 26.04 vs 24.04: PHP 8.5.4 vs 8.3.6, MariaDB 11.8.6 vs 10.11, Redis 8.0.5 vs 7.0.15,
nginx 1.28.3 vs 1.24. No role change was needed for either release — the PHP paths are built from
`php_version`, and `packages_common` falls back to the highest available version when the pinned
one is absent.

## Known limitations

- **Public DNS.** `*.vitalikuts.online` is answered by a wildcard (`45.54.28.11`, a host serving
  "Website Filtered"). An `A` record created in the Cloudflare zone the current token can see is
  not authoritative for that name, so `gcp.vitalikuts.online` does not reach this box. The site is
  reachable at the origin (`curl --resolve gcp.vitalikuts.online:443:<ip>`) until an `A` record is
  added in the zone that actually serves the domain.
- **PHP 8.3 is not installable on 26.04**: the ondrej PPA publishes an empty `resolute` pocket
  (a 20-byte `Packages.gz`). MODX therefore runs on 8.5.4 here, and it renders — the "≤ 8.3" lock
  deserves a scenario-level retest, not just a version check.
- **`intl` is not installed** — it is absent from the `packages_common` PHP list, so this matches
  prod rather than being a stand regression.
- **No `deploy.sh` target.** Promotion to a first-class `dev-gcp` needs: a target in
  `lib/cli.sh`, credentials in `lib/env.sh`, a check in `lib/preflight.sh`, `dev-gcp` in the
  `deploy.yml` dropdown, and `server_ip`/`ansible_host` outputs. Roughly half a day.

## Teardown

`.github/workflows/gcp-instance.yml` **is already on `main`** (verified 2026-12-07), so
`workflow_dispatch` is available there. Destroy runs from `main` only; the push trigger on `dev`
never destroys:

```bash
gh workflow run gcp-instance.yml --ref main -f action=destroy -f confirm="destroy gcp"
```

The confirmation gate compares `CONFIRM` to the literal string `destroy gcp`
(`gcp-instance.yml:154`). Note the workflow's input description and its error message both say
`destroy dev-gcp`; that text is stale — use the value the code actually checks. Destruction removes
the VM and firewall rules via `terraform destroy -auto-approve` in the `dreamseed-gcp` Terraform
Cloud workspace. There is no need to delete the box through the Compute API from `dev`.

Nothing on the box is a source of truth: the project files and DB come from the backup archive, and
the Terraform state lives in `dreamseed-gcp`.
