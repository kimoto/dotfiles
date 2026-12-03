#!/usr/bin/env bats

# Tests for bin/claude_usage_report.sh: the rate_limit_event of one small
# claude call becomes one usage_reading event with the weekly and 5-hour
# percentages, the token reaches curl only on stdin, and nothing is sent where
# the receiver is not set up, the call gives no reading, or this is the probe.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  REPORT="$REPO_ROOT/bin/claude_usage_report.sh"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/bin"
  # A claude that prints a stream like the real one's, read from $STREAM.
  cat >"$TMP/bin/claude" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$SENT.claude-args"
cat "$STREAM"
SH
  # A curl that answers a read of /usage from $USAGE_REPLY (failing when
  # there is none), and records any other call's argv and stdin.
  cat >"$TMP/bin/curl" <<'SH'
#!/bin/bash
case "$*" in *"/usage?"*)
  cat >/dev/null; [ -e "$USAGE_REPLY" ] || exit 22; cat "$USAGE_REPLY"; exit 0 ;;
esac
printf '%s\n' "$@" >"$SENT.args"
cat >"$SENT.stdin"
SH
  chmod +x "$TMP/bin/claude" "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" SENT="$TMP/sent" STREAM="$TMP/stream.jsonl" USAGE_REPLY="$TMP/usage.tsv"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  unset OTEL_EXPORTER_OTLP_LOGS_ENDPOINT CLAUDE_USAGE_PROBE TELEMETRY_READ_TOKEN
  # The middle line as the real stream has it, one JSON object per line.
  {
    echo '{"type":"system","subtype":"init"}'
    jq -cn '{type: "rate_limit_event", rate_limit_info: {status: "allowed", isUsingOverage: false,
      unifiedWindows: {seven_day: {utilization: 0.594, resetsAt: 1796497200, status: "allowed"},
                       five_hour: {utilization: 0.12, resetsAt: 1796400000}}}}'
    echo '{"type":"result","total_cost_usd":0.0016}'
  } >"$STREAM"
}

teardown() {
  rm -rf "$TMP"
}

# attrs: the sent event's attributes as one {key: value} object.
attrs() {
  jq -c '[.resourceLogs[0].scopeLogs[0].logRecords[0].attributes[]
    | {(.key): .value.stringValue}] | add' <<<"$(grep '^{' "$SENT.args")"
}

@test "a reading is sent with both windows and the status; the token only on stdin" {
  run "$REPORT"
  [ "$status" -eq 0 ]
  grep -qx 'https://receiver.example/v1/logs' "$SENT.args"
  ! grep -q tok123 "$SENT.args"
  grep -q 'Authorization: Bearer tok123' "$SENT.stdin"
  a=$(attrs)
  [ "$(jq -r '."event.name"' <<<"$a")" = usage_reading ]
  [ "$(jq -r '."usage.seven_day_pct"' <<<"$a")" = 59.4 ]
  [ "$(jq -r '."usage.seven_day_resets_at"' <<<"$a")" = 1796497200 ]
  [ "$(jq -r '."usage.five_hour_pct"' <<<"$a")" = 12 ]
  [ "$(jq -r '."usage.status"' <<<"$a")" = allowed ]
  [ "$(jq -r '."usage.overage"' <<<"$a")" = false ]
  [ "$(jq -r '.resourceLogs[0].resource.attributes[0].value.stringValue' \
    <<<"$(grep '^{' "$SENT.args")")" = claude-usage ]
}

@test "the probe runs without the owner's settings, tools or MCP servers" {
  run "$REPORT"
  grep -qx -- '--setting-sources' "$SENT.claude-args"
  grep -qx -- '--strict-mcp-config' "$SENT.claude-args"
  grep -qx -- '--tools' "$SENT.claude-args"
}

@test "a window the reply leaves out is left out, not sent empty" {
  sed -i.bak 's/,"five_hour":{[^}]*}//' "$STREAM"
  run "$REPORT"
  a=$(attrs)
  [ "$(jq -r '."usage.seven_day_pct"' <<<"$a")" = 59.4 ]
  [ "$(jq -r 'has("usage.five_hour_pct")' <<<"$a")" = false ]
}

@test "nothing is sent when the call gives no reading" {
  grep -v rate_limit_event "$STREAM" >"$STREAM.new" && mv "$STREAM.new" "$STREAM"
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.args" ]
}

@test "nothing is sent where the receiver is not set up" {
  unset TELEMETRY_INGEST_TOKEN
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.claude-args" ]
}

@test "the probe's own session does not probe again" {
  CLAUDE_USAGE_PROBE=1 run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.claude-args" ]
}

# usage_reply <seconds ago>: the receiver's answer, with its last reading that old.
usage_reply() {
  {
    echo '# window: ts, week_pct, week_resets_at, five_hour_pct, five_hour_resets_at, status'
    printf '%s\t59\t1796497200\t\t\tallowed\n' "$(date -u -d "@$(( $(date +%s) - 7200 ))" +%FT%T.000Z)"
    printf '%s\t60\t1796497200\t\t\tallowed\n' "$(date -u -d "@$(( $(date +%s) - $1 ))" +%FT%T.000Z)"
  } >"$USAGE_REPLY"
}

@test "a reading under half an hour old means no probe" {
  export TELEMETRY_READ_TOKEN=read1
  usage_reply 600
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.claude-args" ]
}

@test "an older last reading, or a receiver that cannot answer, means a probe" {
  export TELEMETRY_READ_TOKEN=read1
  usage_reply 2400
  run "$REPORT"
  [ -e "$SENT.args" ]
  rm -f "$SENT".* "$USAGE_REPLY"
  run "$REPORT"
  [ -e "$SENT.args" ]
}
