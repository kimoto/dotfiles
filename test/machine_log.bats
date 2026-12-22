#!/usr/bin/env bats

# Tests for bin/machine_log.sh record and at. What they pin down is that a
# look back lands on the right minute with the right culprit: a sample filed
# under another time, or a command name that breaks the insert, sends "why was
# it slow at 07:15" the wrong way.

bats_require_minimum_version 1.5.0


setup() {
    SCRIPT="$BATS_TEST_DIRNAME/../bin/machine_log.sh"
    TMP="$(mktemp -d)"
    export MACHINE_LOG_DIR="$TMP/log" CPU_WINDOW_NCPU=8 TZ=UTC
    T0="Mon Oct 26 09:00:00 2026"
    printf '  100 %s  10:00.00 /usr/libexec/busyd\n  200 %s  0:01.00 /A.app/Helper (Renderer)\n' "$T0" "$T0" >"$TMP/a"
    {
        printf '  100 %s  10:30.00 /usr/libexec/busyd\n' "$T0"
        printf '  200 %s  0:16.00 /A.app/Helper (Renderer)\n' "$T0"
        printf "  300 %s  0:06.00 /bin/it's new\n" "$T0"
    } >"$TMP/b"
    SYS=$'2.50\t73\t0.00'
    RSS=$'2048000 100 /usr/libexec/busyd\n1024 300 /bin/small'
    # 2026-12-19 07:15:00 UTC
    TS=1797664500
}

teardown() {
    rm -rf "$TMP"
}

@test "a sample is found again by its minute, with its busiest process first" {
    run "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    [ "$status" -eq 0 ]
    run "$SCRIPT" at 2026-12-19 07:15
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "2026-12-19 07:15:00  (30s window)  load 2.5  mem free 73%  swap 0.0M" ]
    [ "${lines[2]}" = "$(printf '  12.5\t100\t/usr/libexec/busyd')" ]
}

@test "a command with a quote and spaces is stored whole, and a new process is not marked in the record" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run "$SCRIPT" at 2026-12-19 07:15
    [[ "$output" == *$'\t300\t'"/bin/it's new"* ]]
    [[ "$output" == *$'\t200\t/A.app/Helper (Renderer)'* ]]
    [[ "$output" != *"(new)"* ]]
}

@test "memory is kept per process in MB" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run "$SCRIPT" at 2026-12-19 07:15
    [[ "$output" == *$'  2000\t100\t/usr/libexec/busyd'* ]]
}

@test "the nearest sample is the one shown, not the first" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 $((TS + 600)) $'9.00\t10\t0.00' "$RSS"
    run "$SCRIPT" at 2026-12-19 07:24
    [[ "${lines[0]}" == "2026-12-19 07:25:00"* ]]
    run "$SCRIPT" at 2026-12-19 07:16
    [[ "${lines[0]}" == "2026-12-19 07:15:00"* ]]
}

@test "a window that spans sleep keeps the system line but no CPU culprits" {
    # 30s is past three 5s intervals, and busyd's 30s of CPU would still list it.
    MACHINE_LOG_INTERVAL=5 "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run "$SCRIPT" at 2026-12-19 07:15
    [ "${lines[1]}" = "cpu not measured (the window spanned sleep or a clock change)" ]
    [ "${lines[2]}" = "rss MB" ]
}

@test "the latest sample is also left as a file for live readers" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    [[ "$(head -1 "$MACHINE_LOG_DIR/latest.tsv")" == "2026-12-19 07:15:00"* ]]
}

@test "samples older than the keep window are dropped" {
    MACHINE_LOG_KEEP_DAYS=1 "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    MACHINE_LOG_KEEP_DAYS=1 "$SCRIPT" record "$TMP/a" "$TMP/b" 30 $((TS + 2 * 86400)) "$SYS" "$RSS"
    [ "$(sqlite3 "$MACHINE_LOG_DIR/machine.db" 'SELECT count(*) FROM samples')" = 1 ]
    [ "$(sqlite3 "$MACHINE_LOG_DIR/machine.db" "SELECT count(*) FROM procs WHERE ts=$TS")" = 0 ]
}

@test "a window of exactly three intervals still names its culprits" {
    MACHINE_LOG_INTERVAL=10 "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run "$SCRIPT" at 2026-12-19 07:15
    [ "${lines[2]}" = "$(printf '  12.5\t100\t/usr/libexec/busyd')" ]
}

@test "only the top ten CPU users are kept" {
    : >|"$TMP/many0"; : >|"$TMP/many1"
    for i in $(seq 1 12); do
        printf '  %s %s  0:00.00 /bin/p%s\n' "$i" "$T0" "$i" >>"$TMP/many0"
        printf '  %s %s  0:%02d.00 /bin/p%s\n' "$i" "$T0" "$((i + 10))" "$i" >>"$TMP/many1"
    done
    "$SCRIPT" record "$TMP/many0" "$TMP/many1" 30 "$TS" "$SYS" "$RSS"
    [ "$(sqlite3 "$MACHINE_LOG_DIR/machine.db" "SELECT count(*) FROM procs WHERE kind='cpu'")" = 10 ]
    [ "$(sqlite3 "$MACHINE_LOG_DIR/machine.db" "SELECT command FROM procs WHERE kind='cpu' AND rank=1")" = /bin/p12 ]
}

@test "recording the same minute twice replaces it instead of failing" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" $'1.00\t50\t0.00' "$RSS"
    [ "$status" -eq 0 ]
    run "$SCRIPT" at 2026-12-19 07:15
    [[ "${lines[0]}" == *"load 1.0 "* ]]
}

@test "a failed CPU diff fails the sample instead of storing an idle minute" {
    run "$SCRIPT" record "$TMP/missing" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    [ "$status" -ne 0 ]
    [ ! -e "$MACHINE_LOG_DIR/machine.db" ] ||
        [ "$(sqlite3 "$MACHINE_LOG_DIR/machine.db" 'SELECT count(*) FROM samples')" = 0 ]
}

@test "a sample far from the asked time says how far, as a positive count" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    run --separate-stderr "$SCRIPT" at 2026-12-19 07:25
    [ "$status" -eq 0 ]
    [ "$stderr" = "nearest sample is 10 min away (the Mac was probably asleep)" ]
}

@test "no record and an unreadable time are errors, not empty answers" {
    run "$SCRIPT" at 2026-12-19 07:15
    [ "$status" -eq 1 ]
    run "$SCRIPT" at 2026-12-19 7h15
    [ "$status" -eq 2 ]
}

@test "a window of zero seconds keeps the system line and names no culprit" {
    run "$SCRIPT" record "$TMP/a" "$TMP/b" 0 "$TS" "$SYS" "$RSS"
    [ "$status" -eq 0 ]
    run "$SCRIPT" at 2026-12-19 07:15
    [[ "${lines[0]}" == "2026-12-19 07:15:00"* ]]
    [ "${lines[1]}" = "cpu not measured (the window spanned sleep or a clock change)" ]
}

@test "a failed write fails the sample instead of reporting success" {
    "$SCRIPT" record "$TMP/a" "$TMP/b" 30 "$TS" "$SYS" "$RSS"
    # Only the write fails; reading back still works, so nothing later masks the failure.
    sqlite3 "$MACHINE_LOG_DIR/machine.db" \
        "CREATE TRIGGER full BEFORE INSERT ON samples BEGIN SELECT RAISE(ABORT, 'disk full'); END;"
    run "$SCRIPT" record "$TMP/a" "$TMP/b" 30 $((TS + 60)) "$SYS" "$RSS"
    [ "$status" -ne 0 ]
}
