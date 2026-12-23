#!/usr/bin/env bats
# Unit tests for the pure message helpers extracted from scripts/RESTORE_ALL.sh.
# Only the helper file is sourced; colours are stubbed, so no production state
# (locks, env, services, logs) is touched.

setup() {
    set -euo pipefail
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    CYAN="<cyan>"
    GREEN="<green>"
    YELLOW="<yellow>"
    NC="<nc>"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/scripts/restore_helpers.sh"
}

@test "print_header: frames its argument with the coloured rules" {
    run print_header "Restore complete (12s)"

    [ "$status" -eq 0 ]
    [ "$output" = $'\n<cyan>======================================<nc>\n<cyan>  Restore complete (12s)<nc>\n<cyan>======================================<nc>' ]
}

@test "print_header: an empty title still prints the full frame" {
    run print_header ""

    [ "$status" -eq 0 ]
    [ "$output" = $'\n<cyan>======================================<nc>\n<cyan>  <nc>\n<cyan>======================================<nc>' ]
}

@test "show_menu: lists the four restore choices" {
    run show_menu

    [ "$status" -eq 0 ]
    [ "$output" = $'<yellow>🎯 What to restore?<nc>\n\n  <green>1<nc>) Project files only\n  <green>2<nc>) Database only\n  <green>3<nc>) Project + database\n  <green>4<nc>) Exit' ]
}

@test "helpers do not read or change main-flow state" {
    MODE="--auto-latest"
    RESTORE_LOG="/should/not/be/touched.log"

    run print_header "state check"
    [ "$status" -eq 0 ]
    [ "$MODE" = "--auto-latest" ]
    [ "$RESTORE_LOG" = "/should/not/be/touched.log" ]
    [ ! -e /should/not/be/touched.log ]
}
