# ADR-015: Dev backup pipeline mirrors prod, but dev artifacts are never consumed

- **Status:** Accepted
- **Date:** 2026-12-08

## Context

Dev is ephemeral and is regularly rebuilt or switched off. It restores its data
from production, so its own cloud archives are not a recovery source (ADR-003,
and the explicit note in `ansible/group_vars/all.yml:45`).

The *pipeline* is nevertheless kept identical to prod on purpose: the same
`smart_backup.sh` cron at `:00`, `upload_backups_to_gdrive.sh` at `:05`,
`verify_backups.sh` at `04:30`, the same retention rules, and the same encrypted
`gdrive-crypt:` remote. Dev writes to `*-dev-hetz` paths instead of the unsuffixed
prod paths. A 2026-12-08 check showed all three dev paths fresh (DB newest 12:00,
project 18:00 previous day, Redis 12:00) and `verify_backups` green with
`Cloud backups OK: 2 project, 101 DB (newest 0h)`.

One deliberate difference exists: `upload_backups_to_gdrive.sh` only uploads map
tiles when `ENV_SUFFIX` is empty (prod). `tiles-dev-hetz` therefore does not
exist. The gate protects the prod invariant that a cloud project archive must
never appear before its tiles artifact; on dev the tiles payload is never
restored and is ~363 MB per unique hash.

## Decision

Keep the current design. Dev exercises the same backup/upload/verify pipeline as
prod so regressions surface on a disposable host, but its cloud archives are
never consumed and tiles are intentionally prod-only.

## Consequences

- Backup-path bugs are caught on dev without risking prod data, which is the
  purpose of the parity.
- An empty `tiles-dev-hetz` path is expected, not a defect. An earlier audit
  flagged it as stale/missing backups; that finding was wrong.
- Dev cloud DB/project/Redis freshness is already asserted by `verify_backups.sh`,
  including the fail-closed cloud timestamp check added in December 2026.
- Revisit if dev ever becomes a source of truth or if a restore path starts
  consuming dev tiles; only then should the tiles gate be removed, accepting the
  extra storage and upload time.
