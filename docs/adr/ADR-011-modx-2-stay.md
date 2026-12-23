# ADR-011: Stay on MODX 2.8.9-pl (3.x migration cancelled)

- **Status:** Accepted
- **Date:** 2026-09-09 (owner decision)

## Context

A MODX 3.x migration was evaluated as a platform refresh. The live site,
playbooks, backup/restore path and role assumptions are all built around the
2.x layout.

## Decision

The migration is **cancelled**. Production and dev stay on **MODX 2.8.9-pl**.
Do not reopen it as an incidental part of other work.

## Consequences

- No 3.x playbooks, migration roles or dual-version branches are maintained.
- Security and dependency updates track the 2.8.9-pl line.
- Reversing this needs a new owner decision and a dedicated migration plan, not
  a Renovate-style version bump.
