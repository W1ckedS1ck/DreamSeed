# ADR-003: Dev mirrors Prod everywhere (one documented exception)

- **Status:** Accepted — amended 2026-12-07 (sole exception recorded)

## Context

Common failure mode of two-environment setups: dev accumulates "skip it for dev" logic until dev no longer predicts prod behavior. Then every prod deploy is the first real test.

## Decision

There is **no "skip for dev" logic, with exactly one documented exception** (recorded 2026-12-07). Dev environments get the same monitoring stack, alerting, backup schedules with cloud upload (separate paths), fail2ban, SSL handling, and check scripts as prod. Dev is ephemeral and can be re-seeded from prod data via the restore pipeline.

The exception is the Telegram bot: `telegram-bot.service` is installed on every target but started
and enabled only when `deploy_env.startswith('prod')` (`ansible-roles/backup/tasks/main.yml:123`
and the matching condition in `ansible-roles/backup/handlers/main.yml:14`). Telegram allows only
**one `getUpdates` poller per bot token**; a second poller on dev returns `Conflict` and kills the
prod poller. Keeping the unit and config on dev preserves the mirror; never "fix" the gate without
first re-architecting (webhook mode or per-environment tokens).

## Consequences

- Slightly higher running cost for dev — bought certainty that every mechanism is exercised continuously
- Playbooks contain zero conditional shortcuts **except** the one bot gate above, which is
  commented at both the task and the handler so it stays auditable
- The `startswith('prod')` form matters: it covers `prod` and `prod-hetz`; an earlier `== 'prod'`
  variant left the bot stopped on prod-hetz
- Drift detection and health checks run identically across environments, so breakage is caught in dev hours before it would reach prod
