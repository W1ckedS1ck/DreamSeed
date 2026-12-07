# ADR-009: A third provider for out-of-band probing and DR rehearsal

- **Status:** Accepted — amended 2026-12-07 (restore claim aligned with the operating procedure)
- **Date:** 2026-12-02

## Context

Production runs on Hetzner behind Cloudflare (ADR-008, ADR-005), backups go
to Google Drive, and the restore path is rehearsed weekly on an ephemeral
Hetzner server (ADR-006). That covers "the server died". Two failure classes
stay untested:

- **Everything that measures availability lives inside the same pair of
  providers.** Better Stack heartbeats are pinged by a cron on the box
  itself, and `check_services.sh` runs on the box. When Cloudflare or a
  Hetzner region has a bad hour, our own view of it is produced by the
  system that is misbehaving.
- **Restore is only ever rehearsed onto the provider we already use.** The
  rehearsal answers "can we rebuild a Hetzner server", not "can we rebuild
  somewhere else", which is exactly the scenario when Hetzner itself is
  unavailable.

A machine at a third provider removes both blind spots for the price of an
idle VM.

## Decision

`terraform/gcp/` provisions a single GCP instance (Free Trial credit now,
`e2-micro` after the credit expires — or deleted, see below) used for:

1. **Out-of-band availability probe.** A five-minute cron on the GCP box
   requests the public site and pings an existing Better Stack heartbeat
   only when the request succeeds. No new alerting vendor, no new dashboard:
   a missing ping is the same alert we already trust, but the measurement
   now originates outside Cloudflare and Hetzner.
2. **Third-provider restore capability, verified once.** The stand runs the same real playbooks,
   but the routine procedure runs `playbook-03-db.yml` with `--skip-tags restore` so production
   project files and DB dumps are **not** copied into a third account. A restore onto another
   provider was executed **once, on 2026-12-02**, as a verification (see below) — it is not a
   quarterly or otherwise scheduled rehearsal. The weekly Hetzner drill (ADR-006) remains the
   recurring rehearsal.

It is deliberately **not** an environment:

- no target in `lib/cli.sh` and no `deploy.sh` path — deployments to it are
  manual, because nobody deploys to it routinely;
- no DNS record points at it, so the open 80/443 rule (Cloudflare ranges
  only, per ADR-005) is inert until someone deliberately points a name at
  it;
- no workspace secrets beyond the trial credentials.

The GCP-specific gate deviations are recorded where the scanner reads them:
public IPv4 (`CKV_GCP_40`, `GCP-0031`), open SSH (`CKV_GCP_2`) and disabled
CSEK (`CKV_GCP_38`) each carry an inline justification in `main.tf`, because
a dev-grade box needs outbound internet and admin access, and CSEK would put
a key into Terraform state.

## Consequences

- One more provider to remember. The cost is bounded by a billing budget and
  the instance is disposable: `terraform destroy` removes everything.
- The probe is an availability/path check, not a latency benchmark — it
  lives in `us-central1`, so its timings say nothing about European users.
- After the trial credit expires the box either becomes `e2-micro` with no
  public IPv4 (~$0) or is destroyed; either way ADR-006 keeps working, so
  nothing depends on this machine for a restore.
- The probe reuses Better Stack, so there is no second paging path to keep
  in sync.
- No production data is routinely staged on GCP: the one-off 2026-12-02 restore proved the path
  works, and the standing procedure deliberately skips that tag. A future rehearsal is an explicit
  decision, not an automatic calendar event.

## Verification (2026-12-02)

The stand was built and exercised end to end on Ubuntu 26.04.1 (`ubuntu-2604-lts-amd64`):
`playbook-01-base`, `playbook-02-web` (with `--skip-tags ssl`), and `playbook-03-db` (with
`restore`) all finished green; the restored MODX site answers 200 on `/`, 200 on `/manager/`, and
the database holds 127 tables. Let's Encrypt issued through the `ssl` role (DNS-01 via Cloudflare).

Two outcomes worth recording:

- Every playbook ran unchanged on 26.04 (PHP 8.5.4, MariaDB 11.8.6). The "MODX needs PHP ≤ 8.3"
  lock is an application constraint that has not yet been retested against 8.5 behaviour, and
  PHP 8.3 cannot be installed on 26.04 (the ondrej PPA has an empty `resolute` pocket).
- The box is **not promoted to a provider**. `*.vitalikuts.online` is answered by a wildcard that
  the Cloudflare zone visible to the current token does not control, so a public hostname needed an
  out-of-band DNS change; and a third provider in the orchestrator would double the maintenance
  surface (linters, drift, backups, monitoring) for a machine that is deliberately disposable.
  Promotion criteria and operating instructions live in `docs/gcp-sidecar.md`.
