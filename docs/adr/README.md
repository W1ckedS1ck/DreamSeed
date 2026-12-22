# Architecture Decision Records

Short, immutable records of significant infrastructure decisions. Each ADR captures the context, the decision, and its consequences — the "why" behind the code. Amendments are recorded in place with a date, not silently rewritten.

| # | Decision | Date | Status |
|---|----------|------|--------|
| [001](ADR-001-provider-split-roots.md) | Provider-split Terraform roots instead of a shared abstraction | 2026-08 (amended 2026-12-07) | Accepted — amended |
| [002](ADR-002-tfc-state-backend.md) | Terraform Cloud as the only state backend | 2026-08-22 | Accepted |
| [003](ADR-003-dev-equals-prod.md) | Dev mirrors Prod everywhere (one documented exception) | 2026-08-22 (amended 2026-12-07) | Accepted — amended |
| [004](ADR-004-redis-sessions.md) | MODX sessions on Redis via the PHP native handler | 2026-08-22 (amended 2026-08) | Accepted — amended |
| [005](ADR-005-cloudflare-only-ingress.md) | Cloudflare-only ingress to origins (GCP stand deviation recorded) | 2026-08-22 (amended 2026-12-07) | Accepted — amended |
| [006](ADR-006-weekly-dr-rehearsal.md) | Weekly automated DR rehearsal | 2026-08-22 | Accepted |
| [007](ADR-007-secrets-architecture.md) | Secrets architecture | 2026-08-22 (amended 2026-06) | Accepted — amended |
| [008](ADR-008-prod-migration-aws-to-hetzner.md) | Production migration from AWS to Hetzner Cloud | 2026-08-21 | Accepted |
| [009](ADR-009-gcp-out-of-band-probe.md) | A third provider for out-of-band probing and DR rehearsal | 2026-12-02 (amended 2026-12-07) | Accepted — amended |
| [010](ADR-010-hero-video-visible.md) | Hero video stays in the DOM and visible; gesture-start only | 2026-11-07 | Accepted |
| [011](ADR-011-modx-2-stay.md) | MODX 3.x migration cancelled — stay on 2.8.9-pl | 2026-09-09 | Accepted |
| [012](ADR-012-cloudflare-cache-override.md) | Cloudflare cache stays `override_origin` | 2026-08-29 (reconfirmed 2026-12-07) | Accepted |
| [013](ADR-013-shared-ssh-key-and-sudo.md) | Shared SSH key and passwordless sudo — accepted residual risk | 2026-12-07 | Accepted |
| [014](ADR-014-no-point-in-time-recovery.md) | No point-in-time recovery for MariaDB | 2026-12-08 | Accepted |
| [015](ADR-015-dev-backup-pipeline-parity.md) | Dev backup pipeline mirrors prod; dev artifacts are never consumed | 2026-12-08 | Accepted |

New ADRs get the next sequential number and never overwrite existing ones; superseded decisions are marked as such, not deleted.
