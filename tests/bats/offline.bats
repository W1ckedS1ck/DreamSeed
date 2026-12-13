#!/usr/bin/env bats
# Unit tests for resolve_offline_ip() (lib/preflight.sh): the --offline IP must
# come from the live source when the local cache is stale. Network is stubbed.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/lib/helpers.sh"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/lib/preflight.sh"

    TARGET="dev-hetz"
    TF_PROVIDER="hetzner"
    DEPLOY_DOMAIN="hetz.vitalikuts.online"
    OFFLINE_MODE=true
    EXISTING_IP=""
    LAST_IP_CACHE="$BATS_TEST_TMPDIR/last_ips.tsv"
    STUB_API_IP=""
    STUB_DNS_IP=""

    hcloud_server_ip() {
        if [[ -n "$STUB_API_IP" ]]; then
            printf '%s\n' "$STUB_API_IP"
        else
            return 1
        fi
    }
    cf_a_record_ip() {
        if [[ -n "$STUB_DNS_IP" ]]; then
            printf '%s\n' "$STUB_DNS_IP"
        else
            return 1
        fi
    }
}

seed_cache() {
    printf '%s\t%s\t%s\t%s\n' "$TARGET" "$1" "$DEPLOY_DOMAIN" "2026-01-01T00:00:00Z" >"$LAST_IP_CACHE"
}

resolve_and_report() {
    resolve_offline_ip
    printf 'ip=%s' "$EXISTING_IP"
}

@test "offline: explicit -i wins and skips live lookups" {
    EXISTING_IP="198.51.100.4"
    STUB_API_IP="203.0.113.10"
    STUB_DNS_IP="203.0.113.11"

    run resolve_and_report
    [ "$status" -eq 0 ]
    [ "$output" = "ip=198.51.100.4" ]
}

@test "offline: Hetzner API beats DNS and cache" {
    seed_cache "203.0.113.1"
    STUB_API_IP="203.0.113.10"
    STUB_DNS_IP="203.0.113.20"

    run resolve_and_report
    [ "$status" -eq 0 ]
    [[ "$output" == *"ip=203.0.113.10"* ]]
}

@test "offline: Cloudflare A record is used when the API has no answer" {
    seed_cache "203.0.113.1"
    STUB_DNS_IP="203.0.113.20"

    run resolve_and_report
    [ "$status" -eq 0 ]
    [[ "$output" == *"ip=203.0.113.20"* ]]
}

@test "offline: falls back to the cached IP when live sources are unavailable" {
    seed_cache "203.0.113.1"

    run resolve_and_report
    [ "$status" -eq 0 ]
    [[ "$output" == *"ip=203.0.113.1"* ]]
}

@test "offline: stale cache is reported and corrected" {
    seed_cache "203.0.113.1"
    STUB_API_IP="203.0.113.10"

    run resolve_offline_ip
    [ "$status" -eq 0 ]
    [[ "$output" == *"Offline cache is stale (203.0.113.1), live IP is 203.0.113.10"* ]]
    [ "$(read_target_ip "$TARGET")" = "203.0.113.10" ]
}

@test "offline: no source at all fails with a clear message" {
    run resolve_offline_ip
    [ "$status" -ne 0 ]
    [[ "$output" == *"could not determine an IP for 'dev-hetz'"* ]]
    [[ "$output" == *"Pass -i <IP> explicitly"* ]]
}

@test "offline: resolver is a no-op when --offline is not set" {
    OFFLINE_MODE=false
    STUB_API_IP="203.0.113.10"

    run resolve_and_report
    [ "$status" -eq 0 ]
    [ "$output" = "ip=" ]
}
