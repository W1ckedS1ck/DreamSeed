#!/usr/bin/env bats
# Unit tests for the tracked-file language check in scripts/lint.sh.
# Fixtures live in a throwaway git repo under bats' per-test temp dir; the real
# checkout is only read (sourced), never modified. No Cyrillic literals appear
# in this file — the check applies to tracked files, including this one.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    # shellcheck source=/dev/null
    source "$REPO_ROOT/scripts/lint.sh" # helpers only; sourced files stop before main

    FIXTURE="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$FIXTURE"
    git -C "$FIXTURE" init -q
    git -C "$FIXTURE" config user.email test@example.invalid
    git -C "$FIXTURE" config user.name test
    printf '%s\n' 'Hello, world.' >"$FIXTURE/english.txt"
    git -C "$FIXTURE" add english.txt
}

# UTF-8 bytes for a Russian greeting, as octal escapes to keep this file English.
cyrillic_line() {
    printf '\320\237\321\200\320\270\320\262\320\265\321\202\n'
}

@test "cyrillic_files: English-only tracked files are clean" {
    run cyrillic_files "$FIXTURE"
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "cyrillic_files: Cyrillic in a tracked file is detected" {
    cyrillic_line >"$FIXTURE/russian.txt"
    git -C "$FIXTURE" add russian.txt

    run cyrillic_files "$FIXTURE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"russian.txt"* ]]
}

@test "cyrillic_files: detection is locale-independent" {
    cyrillic_line >"$FIXTURE/russian.txt"
    git -C "$FIXTURE" add russian.txt

    LC_ALL=C run cyrillic_files "$FIXTURE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"russian.txt"* ]]
}

@test "cyrillic_files: untracked Cyrillic file is ignored" {
    cyrillic_line >"$FIXTURE/untracked.txt"

    run cyrillic_files "$FIXTURE"
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "cyrillic_files: gitignored docs/private note is ignored" {
    mkdir -p "$FIXTURE/docs/private"
    printf 'docs/private/\n' >"$FIXTURE/.gitignore"
    cyrillic_line >"$FIXTURE/docs/private/note.md"
    git -C "$FIXTURE" add .gitignore

    run cyrillic_files "$FIXTURE"
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "run_language_check: passes on an English-only repo" {
    SCRIPT_DIR="$FIXTURE"
    run run_language_check
    [ "$status" -eq 0 ]
    [[ "$output" == *"No Cyrillic text in tracked files"* ]]
}

@test "run_language_check: fails and lists the offending file" {
    SCRIPT_DIR="$FIXTURE"
    cyrillic_line >"$FIXTURE/russian.txt"
    git -C "$FIXTURE" add russian.txt

    run run_language_check
    [ "$status" -eq 1 ]
    [[ "$output" == *"Cyrillic text found in tracked files"* ]]
    [[ "$output" == *"russian.txt"* ]]
}
