#!/usr/bin/env bats
# Unit tests for the cloud freshness check in scripts/verify_backups.sh.
# The script is copied to a sandbox with a tiny .env and stubbed rclone/date;
# local backups are real gzip/tar files so only the cloud case varies.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TMP="$BATS_TEST_TMPDIR"
    BIN="$TMP/bin"
    SCRIPTS="$TMP/scripts"
    mkdir -p "$BIN" "$SCRIPTS" "$TMP/home/.config/rclone"

    ORIG_PATH="$PATH"
    ORIG_HOME="${HOME:-}"

    cp "$REPO_ROOT/scripts/verify_backups.sh" "$SCRIPTS/verify_backups.sh"
    cp "$REPO_ROOT/scripts/common_functions.sh" "$SCRIPTS/common_functions.sh"
    printf 'ENV=dev\n' >"$SCRIPTS/.env"
    : >"$TMP/home/.config/rclone/rclone.conf"

    # GNU-only find is unavailable on macOS, so override the two helpers that
    # use `find -printf` in the copied common_functions.sh (test harness only).
    cat >>"$SCRIPTS/common_functions.sh" <<'EOF'

list_backups() {
    local dir="$1" pat="$2" f
    for f in "$dir"/*; do
        [[ -f "$f" ]] || continue
        [[ "$(basename "$f")" == $pat ]] && printf '%s\n' "$f"
    done
}
rotate_files() { :; }
EOF

    BACKUP_DIR="$TMP/backups"
    PROJECT_DIR="$TMP/project"
    mkdir -p "$BACKUP_DIR/db" "$BACKUP_DIR/project" "$BACKUP_DIR/logs" "$PROJECT_DIR" "$TMP/src"
    printf 'CREATE TABLE t (id INT);\n' | gzip >"$BACKUP_DIR/db/db_test.sql.gz"
    printf 'data' >"$TMP/src/file.txt"
    tar -czf "$BACKUP_DIR/project/DreamSeed_test.tar.gz" -C "$TMP/src" file.txt

    # rclone stub: non-empty file counts, plus a controllable timestamp listing.
    cat >"$BIN/rclone" <<'EOF'
#!/bin/bash
[[ "$1" == "lsf" ]] || exit 1
path="$2"
flag="${3:-}"
if [[ "$flag" == "--format" ]]; then
    case "${CLOUD_TS_MODE:-fresh}" in
        empty) exit 0 ;;
        stale) echo '2020-01-01 00:00:00'; exit 0 ;;
        *) /bin/date '+%Y-%m-%d %H:%M:%S'; exit 0 ;;
    esac
fi
case "$path" in
    *project* | *db*)
        echo "backup_1.sql.gz"
        echo "backup_2.sql.gz"
        ;;
esac
exit 0
EOF

    # date stub: emulate GNU `date -d` for the rclone timestamp on both
    # GNU and BSD environments; everything else delegates to /bin/date.
    cat >"$BIN/date" <<'EOF'
#!/bin/bash
if [[ "$1" == "-d" ]]; then
    ts="$2"
    shift 2
    if [[ "$1" == "+%s" ]]; then
        /bin/date -d "$ts" +%s 2>/dev/null && exit 0
        /bin/date -j -f '%Y-%m-%d %H:%M:%S' "$ts" +%s 2>/dev/null && exit 0
        exit 1
    fi
fi
exec /bin/date "$@"
EOF

    # stat stub: GNU `-c %Y` on Linux, BSD `-f %m` on macOS.
    cat >"$BIN/stat" <<'EOF'
#!/bin/bash
if [[ "$1" == "-c" && "$2" == "%Y" ]]; then
    shift 2
    /usr/bin/stat -c %Y "$@" 2>/dev/null && exit 0
    exec /usr/bin/stat -f %m "$@"
fi
exec /usr/bin/stat "$@"
EOF

    printf '#!/bin/bash\nexit 0\n' >"$BIN/curl"
    # BSD zcat only reads .Z files; GNU zcat (as on the servers) reads .gz.
    printf '#!/bin/bash\nexec gzip -cd "$@"\n' >"$BIN/zcat"
    chmod +x "$BIN/rclone" "$BIN/date" "$BIN/stat" "$BIN/curl" "$BIN/zcat"

    export PATH="$BIN:$PATH"
    export HOME="$TMP/home"
    export BACKUP_DIR PROJECT_DIR
    export CLOUD_TS_MODE=fresh
    export VERIFY_NO_ALERT=true
    LOG_FILE="$BACKUP_DIR/logs/verify_$(/bin/date +%Y-%m-%d).log"
    export LOG_FILE
}

teardown() {
    export PATH="$ORIG_PATH"
    export HOME="$ORIG_HOME"
}

@test "empty cloud timestamp listing fails verification with a clear message" {
    export CLOUD_TS_MODE=empty

    run bash "$SCRIPTS/verify_backups.sh" --no-alert
    [ "$status" -eq 1 ]
    run cat "$LOG_FILE"
    [[ "$output" == *"Cloud DB backup timestamp listing empty/failed"* ]]
    [[ "$output" != *"All verifications passed"* ]]
}

@test "fresh cloud timestamp listing passes verification at 0h" {
    export CLOUD_TS_MODE=fresh

    run bash "$SCRIPTS/verify_backups.sh" --no-alert
    [ "$status" -eq 0 ]
    run cat "$LOG_FILE"
    [[ "$output" == *"Cloud backups OK"* ]]
    [[ "$output" == *"newest 0h"* ]]
    [[ "$output" == *"All verifications passed"* ]]
}

@test "stale cloud timestamp still fails verification" {
    export CLOUD_TS_MODE=stale

    run bash "$SCRIPTS/verify_backups.sh" --no-alert
    [ "$status" -eq 1 ]
    run cat "$LOG_FILE"
    [[ "$output" == *"Cloud DB backup STALE"* ]]
}
