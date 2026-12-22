#!/bin/bash

# Keeps a minute-by-minute record of what this Mac was busy with, so "it was
# slow at 07:15" can be looked up afterwards instead of reproduced. The CPU
# figures come from cpu_window.sh --diff over the minute, never top's instant
# value; the record stays on this machine in SQLite.
#
#   machine_log.sh daemon               sample every INTERVAL seconds (launchd runs this)
#   machine_log.sh at [DATE] HH:MM      the sample nearest that time (DATE defaults to today)
#   machine_log.sh install | uninstall  the launchd agent
#   machine_log.sh record PREV CUR SECONDS TS   one sample from two ps snapshots (tests feed this)
#
# Each sample also rewrites $DIR/latest.tsv, for a menu bar or any other live
# reader that should not open the database.

set -euo pipefail

LABEL=local.dotfiles.machine-log
DIR="${MACHINE_LOG_DIR:-$HOME/Library/Application Support/machine-log}"
DB="$DIR/machine.db"
INTERVAL="${MACHINE_LOG_INTERVAL:-60}"
# 14 days: enough to look back at last week's "it was slow", ~3 MB at 10 rows a minute.
KEEP_DAYS="${MACHINE_LOG_KEEP_DAYS:-14}"
TOP=10
# A window longer than this spans sleep: its CPU average says nothing about any minute.
MAX_WINDOW=$((INTERVAL * 3))
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)

usage() {
    grep '^#   machine_log.sh' "$0" | sed 's/^# *//' >&2
    exit 2
}

init_db() {
    mkdir -p "$DIR"
    sqlite3 "$DB" >/dev/null <<'SQL'
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS samples (
  ts INTEGER PRIMARY KEY,      -- unix seconds at the end of the window
  window_s INTEGER NOT NULL,
  load1 REAL, mem_free_pct INTEGER, swap_used_mb REAL,
  cpu_measured INTEGER NOT NULL  -- 0: the window spanned sleep or a clock change
);
CREATE TABLE IF NOT EXISTS procs (
  ts INTEGER NOT NULL, kind TEXT NOT NULL,  -- 'cpu' (machine%) or 'rss' (MB)
  rank INTEGER NOT NULL, value REAL NOT NULL, pid INTEGER, command TEXT,
  PRIMARY KEY (ts, kind, rank)
);
SQL
}

sql_quote() {
    local q="'"
    printf "'%s'" "${1//$q/$q$q}"
}

snapshot_cpu() { LC_ALL=C ps -Ao pid=,lstart=,time=,comm=; }

system_now() {
    local load free swap
    load=$(sysctl -n vm.loadavg | awk '{print $2}')
    free=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/ {sub(/%/, "", $2); print $2}')
    swap=$(sysctl -n vm.swapusage | sed -n 's/.*used = \([0-9.]*\)M.*/\1/p')
    printf '%s\t%s\t%s\n' "$load" "${free:-NULL}" "${swap:-NULL}"
}

top_rss() { LC_ALL=C ps -Ao rss=,pid=,comm= | sort -rn | head -n "$TOP"; }

# record PREV CUR SECONDS TS [SYSTEM_TSV [RSS]]: the last two default to this machine now.
record() {
    local prev=$1 cur=$2 secs=$3 ts=$4 sys rss cpu="" rank measured=0
    sys=${5:-$(system_now)}
    rss=${6-$(top_rss)}
    # A failed diff must fail the sample: an empty CPU list would read as an idle minute.
    # A window of 0 or less (the clock moved back) has no CPU figure but keeps the system line.
    if [ "$secs" -gt 0 ] && [ "$secs" -le "$MAX_WINDOW" ]; then
        cpu=$("$HERE/cpu_window.sh" --diff "$prev" "$cur" "$secs") || return 1
        measured=1
    fi
    init_db
    {
        echo "BEGIN;"
        echo "DELETE FROM procs WHERE ts = $ts;"
        IFS=$'\t' read -r load free swap <<<"$sys"
        echo "INSERT OR REPLACE INTO samples VALUES
            ($ts, $secs, ${load:-NULL}, ${free:-NULL}, ${swap:-NULL}, $measured);"
        rank=0
        while IFS=$'\t' read -r _core machine pid cmd; do
            [ -n "${pid:-}" ] || continue
            rank=$((rank + 1))
            [ "$rank" -le "$TOP" ] || break
            cmd=${cmd%  (new)}
            echo "INSERT INTO procs VALUES ($ts, 'cpu', $rank, ${machine// /}, $pid, $(sql_quote "$cmd"));"
        done <<<"$cpu"
        rank=0
        while read -r kb pid cmd; do
            [ -n "${kb:-}" ] || continue
            rank=$((rank + 1))
            echo "INSERT INTO procs VALUES ($ts, 'rss', $rank, $((kb / 1024)), $pid, $(sql_quote "$cmd"));"
        done <<<"$rss"
        echo "DELETE FROM samples WHERE ts < $ts - $KEEP_DAYS * 86400;"
        echo "DELETE FROM procs WHERE ts < $ts - $KEEP_DAYS * 86400;"
        echo "COMMIT;"
    } | sqlite3 -bail "$DB" || return 1
    write_latest "$ts"
}

show() {
    local ts=$1
    sqlite3 -separator $'\t' "$DB" "SELECT datetime(ts,'unixepoch','localtime'), window_s,
        load1, mem_free_pct, swap_used_mb FROM samples WHERE ts=$ts;" |
        awk -F'\t' '{printf "%s  (%ss window)  load %s  mem free %s%%  swap %sM\n", $1, $2, $3, $4, $5}'
    local measured
    measured=$(sqlite3 "$DB" "SELECT cpu_measured FROM samples WHERE ts=$ts;")
    # Said outright, so an unmeasured minute is not read as an idle one.
    if [ "$measured" = 1 ]; then
        echo "cpu machine%"
        top_of "$ts" cpu '%6.1f'
    else
        echo "cpu not measured (the window spanned sleep or a clock change)"
    fi
    echo "rss MB"
    top_of "$ts" rss '%6d'
}

top_of() {
    sqlite3 -separator $'\t' "$DB" "SELECT printf('$3', value), pid, command FROM procs
        WHERE ts=$1 AND kind='$2' ORDER BY rank;"
}

write_latest() {
    local tmp="$DIR/.latest.tsv"
    show "$1" >|"$tmp" && mv -f "$tmp" "$DIR/latest.tsv"
}

at() {
    local when target ts gap
    # Seconds spelled out: BSD date fills missing ones from the clock, which moves the target.
    case $# in
        1) when="$(date +%Y-%m-%d) $1:00" ;;
        2) when="$1 $2:00" ;;
        *) usage ;;
    esac
    # BSD date first (macOS), GNU date for the CI runner.
    target=$(date -j -f '%Y-%m-%d %H:%M:%S' "$when" +%s 2>/dev/null || date -d "$when" +%s 2>/dev/null) ||
        { echo "cannot read time: $when" >&2; exit 2; }
    [ -r "$DB" ] || { echo "no record yet: $DB" >&2; exit 1; }
    ts=$(sqlite3 "$DB" "SELECT ts FROM samples ORDER BY abs(ts - $target) LIMIT 1;")
    [ -n "$ts" ] || { echo "no record yet: $DB" >&2; exit 1; }
    gap=$((ts > target ? ts - target : target - ts))
    if [ "$gap" -gt "$MAX_WINDOW" ]; then
        echo "nearest sample is $((gap / 60)) min away (the Mac was probably asleep)" >&2
    fi
    show "$ts"
}

daemon() {
    mkdir -p "$DIR"
    local prev="$DIR/.prev" cur="$DIR/.cur" t0 t1
    snapshot_cpu >|"$prev"
    t0=$(date +%s)
    while sleep "$INTERVAL"; do
        snapshot_cpu >|"$cur"
        t1=$(date +%s)
        record "$prev" "$cur" $((t1 - t0)) "$t1" || echo "$(date '+%F %T') record failed" >&2
        mv -f "$cur" "$prev"
        t0=$t1
    done
}

install_agent() {
    [ "$(uname)" = Darwin ] || { echo "launchd is macOS-only; skipping." >&2; exit 0; }
    local agents="$HOME/Library/LaunchAgents" logs="$HOME/Library/Logs/dotfiles"
    local plist="$agents/$LABEL.plist" domain main bin
    domain="gui/$(id -u)"
    # The main checkout, not a worktree: KeepAlive on a removed worktree's path fails silently.
    main=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir) ||
        { echo "install from a git checkout of dotfiles: $HERE" >&2; exit 1; }
    main=$(dirname "$main")
    bin="$main/bin/machine_log.sh"
    [ -x "$bin" ] || { echo "not in the main checkout yet: $bin (merge first)" >&2; exit 1; }
    mkdir -p "$agents" "$logs"
    cat >|"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$bin</string><string>daemon</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardErrorPath</key><string>$logs/machine-log.log</string>
</dict>
</plist>
EOF
    launchctl bootout "$domain/$LABEL" >/dev/null 2>&1 || true
    # bootout returns before the old service is gone, and bootstrap fails until it is.
    local try
    for try in 1 2 3 4 5; do
        launchctl bootstrap "$domain" "$plist" 2>/dev/null && break
        [ "$try" -lt 5 ] || { echo "launchctl bootstrap failed for $plist" >&2; exit 1; }
        sleep 1
    done
    echo "installed $LABEL; record in $DB"
}

uninstall_agent() {
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
    echo "removed $LABEL (the record in $DB is kept)"
}

case "${1:-}" in
    daemon) daemon ;;
    at) shift; at "$@" ;;
    install) install_agent ;;
    uninstall) uninstall_agent ;;
    # Called under || as the daemon calls it, where set -e is off: the tests see its failures.
    record) shift; [ "$#" -ge 4 ] || usage; record "$@" || exit 1 ;;
    *) usage ;;
esac
