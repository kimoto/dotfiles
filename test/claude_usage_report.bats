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
  unset OTEL_EXPORTER_OTLP_LOGS_ENDPOINT CLAUDE_USAGE_PROBE
  export TELEMETRY_READ_TOKEN=read1
  # The receiver's answer when nothing came in the last day.
  echo '# window: ts, week_pct, week_resets_at, five_hour_pct, five_hour_resets_at, status' >"$USAGE_REPLY"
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
  grep -q 'x-ingest-key: tok123' "$SENT.stdin"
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

# The token goes wherever the endpoint says, so a generic OTLP variable that
# some other tool or an opened repo's settings points elsewhere must not move it.
@test "the generic OTLP endpoint does not redirect the token away from TELEMETRY_URL" {
  export OTEL_EXPORTER_OTLP_LOGS_ENDPOINT=https://other.example/v1/logs
  run "$REPORT"
  [ "$status" -eq 0 ]
  grep -qx 'https://receiver.example/v1/logs' "$SENT.args"
  ! grep -q other.example "$SENT.args"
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

@test "a call that gives no reading is sent as one, so a broken probe stops at one an hour" {
  grep -v rate_limit_event "$STREAM" >"$STREAM.new" && mv "$STREAM.new" "$STREAM"
  run "$REPORT"
  [ "$status" -eq 0 ]
  a=$(attrs)
  [ "$(jq -r '."usage.status"' <<<"$a")" = no_reading ]
  [ "$(jq -r 'has("usage.seven_day_pct")' <<<"$a")" = false ]
}

@test "a generic OTLP endpoint without TELEMETRY_URL sends nothing and says why on stderr" {
  export OTEL_EXPORTER_OTLP_LOGS_ENDPOINT=https://other.example/v1/logs
  unset TELEMETRY_URL
  run --separate-stderr "$REPORT"
  [ "$status" -eq 0 ]
  [[ $stderr == *"TELEMETRY_URL is not set"* ]]
  [ ! -e "$SENT.claude-args" ]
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

# reading_ago <seconds>: add a reading that old to the receiver's answer.
reading_ago() {
  printf '%s\t59\t1796497200\t\t\tallowed\n' \
    "$(date -u -d "@$(( $(date +%s) - $1 ))" +%FT%T.000Z)" >>"$USAGE_REPLY"
}

@test "a reading in the last hour means no call; an older last one means a call" {
  reading_ago 5000
  reading_ago 3000
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.claude-args" ]
  echo '# window' >"$USAGE_REPLY"
  reading_ago 4200
  run "$REPORT"
  [ -e "$SENT.args" ]
}

@test "no call where the receiver cannot be asked: no read token, or no answer" {
  unset TELEMETRY_READ_TOKEN
  run "$REPORT"
  [ ! -e "$SENT.claude-args" ]
  export TELEMETRY_READ_TOKEN=read1
  rm "$USAGE_REPLY"
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.claude-args" ]
}

# The token is written into a curl config line, so a quote, a backslash or a
# line break in it would break that line; such a token is not sent at all.
@test "a token that would break the curl config line is not sent" {
  export TELEMETRY_INGEST_TOKEN='to"k\\1'
  run "$REPORT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.stdin" ]
}
