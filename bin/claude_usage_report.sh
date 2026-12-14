#!/bin/bash
# Sends how much of the subscription's weekly and 5-hour limits is used to the
# owner's telemetry receiver, so the week can be paced from D1 without an
# agent reading sessions. Claude Code learns the figure only from the reply
# to a model call and puts it nowhere a hook can read (not the hook input,
# not the transcript, not its own OTel events), and the statusline that does
# get it never runs headless. So this makes the smallest call there is and
# reads the rate_limit_event of its stream. The limit is the account's, so
# any one session's reading stands for all of them.
#
# Usage: claude_usage_report.sh   (no arguments; run detached)
#
# The call is Haiku with no tools, no settings and a one-line system prompt:
# about 8k tokens, $0.002 at API prices, 3 s. Run at cloud session start,
# at most once an hour: a failed call is sent as a reading too, so a broken
# probe also stops at one an hour, and shows up in D1 instead of retrying.
#
# Sends only where the receiver is set up (TELEMETRY_INGEST_TOKEN, and
# TELEMETRY_URL); elsewhere it does nothing. The generic OTLP endpoint
# variable is not read: any tool or repo setting can point it elsewhere, and
# the ingest token goes wherever the endpoint says.
# ⚠️ The token goes to curl on stdin, never in argv (security.md).
set -uo pipefail

# The probe is itself a Claude Code session; this keeps it from probing.
[ -z "${CLAUDE_USAGE_PROBE:-}" ] || exit 0

token=${TELEMETRY_INGEST_TOKEN:-}
endpoint=""
[ -z "${TELEMETRY_URL:-}" ] || endpoint="${TELEMETRY_URL%/}/v1/logs"
[ -n "$token" ] && [ -z "${TELEMETRY_URL:-}" ] && [ -n "${OTEL_EXPORTER_OTLP_LOGS_ENDPOINT:-}" ] &&
  echo "$0: TELEMETRY_URL is not set, so nothing is sent (OTEL_EXPORTER_OTLP_LOGS_ENDPOINT is not used)" >&2
[ -n "$token" ] && [[ $endpoint == https://* ]] || exit 0
# The token is written into a curl config line, where a quote, a backslash or a line break would break it.
[[ $token != *[\"\\$'\n\r']* ]] || exit 0
for c in claude jq curl; do command -v "$c" >/dev/null 2>&1 || exit 0; done

# Once an hour, across all of the 50 to 85 session starts a day. Where the receiver
# cannot be asked (no read token, no answer), nothing is called: a guard
# that cannot see does not get to spend.
[ -n "${TELEMETRY_READ_TOKEN:-}" ] || exit 0
recent=$(printf 'header = "Authorization: Bearer %s"\n' "$TELEMETRY_READ_TOKEN" |
  curl -sSf --max-time 5 -K - "${endpoint%/v1/logs}/usage?days=1" 2>/dev/null) || exit 0
last=$(awk -F '\t' '!/^#/ && NF { ts = $1 } END { print ts }' <<<"$recent")
[ -n "$last" ] && last_s=$(date -d "$last" +%s 2>/dev/null) &&
  [ $(( $(date +%s) - last_s )) -lt 3600 ] && exit 0

# --setting-sources "": the owner's hooks and MCP servers stay out of the probe.
# timeout 60: a hung call must not leave probes piling up.
info=$(CLAUDE_USAGE_PROBE=1 timeout 60 claude -p ok --model claude-haiku-5-5 \
  --tools "" --system-prompt "Reply ok." --setting-sources "" --strict-mcp-config \
  --output-format stream-json --verbose </dev/null 2>/dev/null |
  jq -c 'select(.type == "rate_limit_event") | .rate_limit_info' 2>/dev/null | tail -n 1)
[ -n "$info" ] || info='{"status": "no_reading"}'

# The receiver keeps usage.* keys only from service.name claude-usage.
# Percent to one decimal, as the statusline shows it; absent windows are left out.
body=$(jq -cn --argjson i "$info" --arg t "$(date +%s)000000000" '
  def kv($k; $v): {key: $k, value: {stringValue: ($v | tostring)}};
  def win($name):
    ($i.unifiedWindows[$name] // null) as $w
    | if $w == null or ($w.utilization | type) != "number" then []
      else [kv("usage.\($name)_pct"; ($w.utilization * 1000 | round) / 10),
            kv("usage.\($name)_resets_at"; $w.resetsAt // "")] end;
  {resourceLogs: [{resource: {attributes: [kv("service.name"; "claude-usage")]},
    scopeLogs: [{logRecords: [{timeUnixNano: $t, attributes: (
      [kv("event.name"; "usage_reading"),
       kv("usage.status"; $i.status // ""),
       kv("usage.overage"; $i.isUsingOverage // false)]
      + win("seven_day") + win("five_hour"))}]}]}]}') || exit 0

# --max-time 5: a receiver that hangs must not hold the probe open.
# x-ingest-key as well, for the same reason as claude_telemetry_lib.sh.
printf 'header = "Authorization: Bearer %s"\nheader = "x-ingest-key: %s"\n' "$token" "$token" |
  curl -sS -o /dev/null --max-time 5 -K - -H 'content-type: application/json' \
    --data-binary "$body" "$endpoint" >/dev/null 2>&1
exit 0
