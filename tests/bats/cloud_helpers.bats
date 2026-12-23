#!/usr/bin/env bats
# Cloudflare DNS helpers and cloud-backup pruning: an API failure must never
# look like "no record", and hash-named tiles must be pruned by mtime.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/lib/helpers.sh"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/scripts/common_functions.sh"
    CLOUDFLARE_API_TOKEN="test-token"
    log() { :; }
    _cf_zone_id() { echo "zone1"; }
}

@test "update_cloudflare_dns: API error aborts instead of creating a record" {
    _cfcurl() { return 1; }
    run update_cloudflare_dns "example.com" "203.0.113.5"
    [ "$status" -ne 0 ]
    [[ "$output" == *"API request failed"* ]]
}

@test "update_cloudflare_dns: invalid JSON aborts" {
    _cfcurl() { echo 'not-json'; }
    run update_cloudflare_dns "example.com" "203.0.113.5"
    [ "$status" -ne 0 ]
    [[ "$output" == *"invalid API response"* ]]
}

@test "update_cloudflare_dns: no record creates one" {
    _cfcurl() {
        if [[ "$*" == *"-X POST"* ]]; then echo '{"success":true}'; else echo '{"result":[]}'; fi
    }
    run update_cloudflare_dns "example.com" "203.0.113.5"
    [ "$status" -eq 0 ]
    [[ "$output" == *"→ 203.0.113.5"* ]]
}

@test "update_cloudflare_dns: every duplicate record is reconciled" {
    _cfcurl() {
        case "$*" in
            *"-X PUT"*) printf '%s\n' "$*" >>"$BATS_TEST_TMPDIR/puts"; echo '{"success":true}' ;;
            *) echo '{"result":[{"id":"rec-a","content":"198.51.100.1"},{"id":"rec-b","content":"198.51.100.2"}]}' ;;
        esac
    }
    run update_cloudflare_dns "example.com" "203.0.113.5"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'rec-a' "$BATS_TEST_TMPDIR/puts")" -eq 1 ]
    [ "$(grep -c 'rec-b' "$BATS_TEST_TMPDIR/puts")" -eq 1 ]
}

@test "delete_cloudflare_dns: every matching record is deleted" {
    _cfcurl() {
        case "$*" in
            *"-X DELETE"*) printf '%s\n' "$*" >>"$BATS_TEST_TMPDIR/dels"; echo '{"success":true}' ;;
            *) echo '{"result":[{"id":"rec-a"},{"id":"rec-b"}]}' ;;
        esac
    }
    run delete_cloudflare_dns "example.com"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'rec-a' "$BATS_TEST_TMPDIR/dels")" -eq 1 ]
    [ "$(grep -c 'rec-b' "$BATS_TEST_TMPDIR/dels")" -eq 1 ]
}

@test "delete_cloudflare_dns: API error is reported, not treated as no record" {
    _cfcurl() { return 1; }
    run delete_cloudflare_dns "example.com"
    [ "$status" -ne 0 ]
    [[ "$output" == *"cleanup request failed"* ]]
}

@test "prune_cloud_backups: tiles keep the newest by mtime, not by name" {
    RCLONE_REMOTE="remote"
    REMOTE_BASE="base"
    ENV_SUFFIX=""
    # Oldest archive has the lexicographically LARGEST name.
    rclone_retry() {
        if [ "$1" = "lsf" ]; then
            printf '2026-12-01 10:00:00\tDreamSeed_tiles_zzz.tar.gz\n'
            printf '2026-12-02 10:00:00\tDreamSeed_tiles_aaa.tar.gz\n'
        else
            printf '%s\n' "$*" >>"$BATS_TEST_TMPDIR/deleted"
        fi
    }
    run prune_cloud_backups "tiles" 1
    [ "$status" -eq 0 ]
    grep -q 'zzz' "$BATS_TEST_TMPDIR/deleted"
    ! grep -q 'aaa' "$BATS_TEST_TMPDIR/deleted"
}
