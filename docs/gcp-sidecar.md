# GCP sidecar — test stand and DR rehearsal target

A single VM at a third provider, Terraform-only (`terraform/gcp/`), created and destroyed from the
`[M] GCP Instance` workflow. It is **not an environment**: there is no `deploy.sh` target, no DNS
record it owns, and nothing in CI deploys to it automatically (ADR-009).

Two jobs it does cover:

1. **Out-of-band probing.** A cheap host that is not Cloudflare and not Hetzner can answer "is the
   site up" from a different network than the one that runs it.
2. **Restore rehearsal on another provider.** The weekly `test-restore` drill rebuilds a Hetzner
   server; this box is the only place where a restore is executed somewhere else.

It doubles as a throwaway stand for testing a new OS release against the real playbooks.

## Cost

| Preset | What you get | Bill |
|---|---|---|
| `paid` (default) | e2-medium (2 vCPU / 4 GB), 40 GB pd-balanced, public IPv4 | ~$38/month from the trial credit |
| `free` | e2-micro (2 shared vCPU / 1 GB), 30 GB pd-standard, **no IPv4**, free external IPv6 | $0, ~1 GB of egress/month |

The switch is one flag (`free_tier`) — `paid` in the workflow is `preset=paid`, free is
`preset=free` or the repo variable `GCP_PRESET=free`. Renaming the instance is `GCP_NAME`.

## Running it

```bash
# 1. create / update (workflow_dispatch from main, or a push with the marker on dev)
git commit --allow-empty -m "ci(gcp): apply [gcp-apply]"   # plus a touch of .github/gcp-apply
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

`ANSIBLE_FACT_CACHING=memory` is not optional: the fact cache is keyed by host name, the host is
called `dreamseed` in every inventory, and a cached `php_version` from Hetzner would silently
configure the wrong PHP tree here.

`--skip-tags ssl` keeps certbot out of the run (a stand without a DNS record cannot pass HTTP-01),
and `--skip-tags restore` keeps production data out. `playbook-03-db.yml` includes `restore`,
which pulls the newest backup from
`gdrive-crypt:DreamSeed/backups/` and therefore puts production project files and a production DB
dump on the GCP project. That is the same design as dev-hetz (ADR-008), but it is a third account
with access to that data; decide explicitly before running it.

## What was verified (2026-12-02)

Ubuntu 26.04.1 from the `ubuntu-2604-lts-amd64` image, MODX restored from that day's backup:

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

`workflow_dispatch` is only available for a workflow that exists on the default branch, and `main`
is protected — so from `dev` the box is deleted through the Compute API and the next apply recreates
it. Once this workflow lands on `main`, `action=destroy` (with the typed confirmation) is the way.

Nothing on the box is a source of truth: the project files and DB come from the backup archive, and
the Terraform state lives in `dreamseed-gcp`.
