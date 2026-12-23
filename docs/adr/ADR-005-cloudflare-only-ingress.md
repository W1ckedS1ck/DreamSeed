# ADR-005: Cloudflare-only ingress to origins

- **Status:** Accepted — amended 2026-12-07 (GCP stand deviation recorded)

## Context

The site sits behind Cloudflare (CDN, WAF, DDoS protection, rate limiting on `/manager/`). If origins accept traffic from the whole internet, attackers can bypass every edge control by resolving the origin IP.

## Decision

Origin firewalls (AWS security groups / Hetzner firewalls) allow inbound 80/443 **only from Cloudflare's published IP ranges**, refreshed into Terraform on every plan. Visitor real IPs are restored via `CF-Connecting-IP` + `ngx_http_realip_module`. SSH is the only other open port (Ansible management, fail2ban-guarded).

## Consequences

- Direct-to-origin attacks on 80/443 are structurally impossible, not just filtered
- The origin cannot serve traffic if Cloudflare is down — accepted trade-off; the edge is also the DNS/CDN, so users would not reach the site anyway
- Firewall rules depend on Cloudflare's published ranges staying current — automated via data sources rather than a manual list

## Deviation: GCP dev stand (see ADR-009)

- **Context:** `terraform/gcp/` is not an environment and has no Cloudflare DNS record in front of
  it; it is a disposable stand reached directly for administration and probing.
- **Decision:** the GCP root intentionally has a **public IPv4**, **open SSH** (key-only, root
  login off), and **no CSEK** disk encryption. The Checkov skips (`CKV_GCP_40`, `CKV_GCP_2`,
  `CKV_GCP_38`) carry inline justifications in `terraform/gcp/main.tf`; CSEK would put a key in
  Terraform state. Both SSH and 80/443 are open to `0.0.0.0/0` there — there is no Cloudflare-range
  restriction and no edge WAF on this stand.
- **Consequences:** this rule does **not** apply to the GCP stand and must not be copied to prod or
  dev targets. The stand is not a source of truth; no working public DNS name points at it, so it
  is reached at the origin only; see `docs/gcp-sidecar.md` for its limits.
