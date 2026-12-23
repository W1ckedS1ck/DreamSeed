# ADR-001: Provider-split Terraform roots instead of a shared abstraction

- **Status:** Accepted — amended 2026-12-07 (third-provider trigger retired)
- **Date:** 2026-08 (retrospective; amendment dated 2026-12-07)

## Context

Production started on AWS EC2 and migrated to Hetzner Cloud in August 2026. Both providers must remain deployable: Hetzner runs prod, AWS stays available as a fallback environment. The two stacks share ~80% of their intent (one server, firewall, edge DNS) but differ in provider APIs, instance semantics, and lifecycle protections. A third root (`terraform/gcp/`, ADR-009) arrived in December 2026 and forced a re-read of the original promise below.

## Decision

Keep `terraform/aws/` and `terraform/hetzner/` as **independent root configurations** with shared conventions (naming, tagging, variable contracts) instead of extracting a common "web-server" module.

## Consequences

- ~30 lines of duplication (e.g. Cloudflare IP-range data sources) — accepted, reviewed on change
- No leaky abstraction: each root uses its provider idiomatically (`disable_api_termination` on AWS, `delete_protection` + `rebuild_protection` on Hetzner)
- **Amendment (2026-12-07): the "third provider triggers module extraction" promise is retired.**
  The third provider did arrive, but `terraform/gcp/` is a deliberately disposable, Terraform-only
  stand (ADR-009) with almost no overlap with the web-server roots. Extracting shared modules now
  would be a risky refactor of live prod infrastructure for no operational gain. Independent roots
  remain the decision: duplication stays small, reviewed on change, and each root keeps its own
  provider idioms and state (ADR-002). No shared module was extracted.
