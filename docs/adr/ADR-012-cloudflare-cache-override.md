# ADR-012: Keep Cloudflare cache in override_origin mode

- **Status:** Accepted
- **Date:** 2026-08-29 (revert `99639a5`; reconfirmed 2026-12-07)

## Context

The Cloudflare cache rule was switched to `respect_origin` as a supposed
correctness improvement. A measured **450–550 ms TTFB regression** followed, and
the change was reverted in commit `99639a5`.

## Decision

The cache rule stays **`override_origin`** (TTL 3600, with the cookie-split
bypass for logged-in/session visitors). Do not switch to `respect_origin` again
without a new measurement showing it is faster.

## Consequences

- Edge caching ignores origin `Cache-Control` for anonymous visitors; that is
  intentional and is what keeps TTFB low.
- A successful deploy still needs the full-zone purge step in
  `.github/workflows/deploy.yml` so stale HTML does not linger at the edge.
- A future proposal must include before/after TTFB numbers; a code-only change
  is not sufficient justification.
