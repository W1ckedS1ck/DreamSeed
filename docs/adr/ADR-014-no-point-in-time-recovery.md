# ADR-014: No point-in-time recovery for the MariaDB servers

- **Status:** Accepted
- **Date:** 2026-12-08

## Context

MariaDB runs as a single server per environment with no replication.
`ansible-roles/mariadb/templates/99-optimizations.cnf.j2` deliberately disables
`log_bin` (`expire_logs_days = 0`, `sync_binlog = 0`), and `slow_query_log` is off
with a 10 s threshold. The database is small (~47 MB data + indexes, 129 tables)
and has no error-log findings.

Backups are logical hourly `mysqldump --single-transaction` archives with local
and encrypted off-site retention. The dump does not record binlog coordinates
(`--master-data` is not used). A scheduled GitHub Actions workflow performs a
full DR drill every week against an ephemeral server and restores both the local
and cloud paths (ADR-006), proving RTO < 5 min with RPO <= 1 h.

Dev is disposable by design: it pulls production data on restore and its own
cloud archives are never consumed for recovery (ADR-003; the pipeline itself
mirrors prod per ADR-015). Its database is not a source of
truth, and any PITR data would contain production-derived content plus test
orders/sessions.

## Decision

Do not implement point-in-time recovery. Keep `log_bin` disabled on both dev and
prod; rely on hourly dumps plus the weekly proven restore path. Do not add an
environment-specific exception for dev, because dev must mirror prod (ADR-003).

## Consequences

- A destructive change can only be rolled back to the last hourly dump; up to
  one hour of writes is lost. This is acceptable for dev data.
- No binlog disk usage, no binlog coordinate bookkeeping in `smart_backup.sh`,
  and no second restore path to test in the DR drill.
- Prod inherits the same boundary. If prod ever needs PITR, this ADR must be
  reversed explicitly, not silently flipped in a role.
- Slow query diagnostics are not covered here; enabling `slow_query_log` is a
  separate decision because it changes the shared MariaDB role for prod too.

Revisit triggers: dev becomes an authoritative data source, data appears that
cannot be recreated from prod, a second DB node/replication is added, or a
compliance requirement mandates PITR. The migration path would be ROW binlogs
with a unique `server_id`, 7-day expiry, `sync_binlog = 1`, `--master-data = 2`
in the dump, and a PITR leg in the weekly DR drill.
