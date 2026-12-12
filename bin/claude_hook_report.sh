#!/bin/bash
# Tells the owner's telemetry receiver that one of these Claude Code hooks
# stopped a call, and which one and why. Claude Code's own events name only
# the matcher (PreToolUse:Bash), so without this a week of denials cannot be
# told apart by script, and the wrong hook gets loosened.
#
# Usage: claude_hook_report.sh <script> <why> [session-id]
#   script, why: short words from the caller's fixed list (lowercase, _).
#   Anything else is refused, so a command or a message never reaches it.
#
# Sends only where the receiver is set up (TELEMETRY_INGEST_TOKEN, and
# TELEMETRY_URL); elsewhere it does nothing. The generic OTLP endpoint
# variable is not read: any tool or repo setting can point it elsewhere, and
# the ingest token goes wherever the endpoint says. The send runs detached
# with every descriptor closed, so the hook returns at once and Claude Code is
# not left waiting on a held pipe.
# ⚠️ The token goes to curl on stdin, never in argv (security.md).
set -uo pipefail

script=${1:-} why=${2:-} session=${3:-}
word='^[a-z][a-z0-9_]{0,31}$'
[[ $script =~ $word && $why =~ $word ]] || exit 0
[[ $session =~ ^[A-Za-z0-9_-]{1,64}$ ]] || session=""

token=${TELEMETRY_INGEST_TOKEN:-}
endpoint=""
[ -z "${TELEMETRY_URL:-}" ] || endpoint="${TELEMETRY_URL%/}/v1/logs"
[ -n "$token" ] && [ -z "${TELEMETRY_URL:-}" ] && [ -n "${OTEL_EXPORTER_OTLP_LOGS_ENDPOINT:-}" ] &&
  echo "$0: TELEMETRY_URL is not set, so nothing is sent (OTEL_EXPORTER_OTLP_LOGS_ENDPOINT is not used)" >&2
[ -n "$token" ] && [[ $endpoint == https://* ]] || exit 0
command -v jq >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || exit 0

# The receiver keeps hook.* keys only from service.name claude-hooks.
body=$(jq -cn --arg s "$script" --arg w "$why" --arg id "$session" \
  --arg t "$(date +%s)000000000" '
  def kv($k; $v): {key: $k, value: {stringValue: $v}};
  {resourceLogs: [{resource: {attributes: [kv("service.name"; "claude-hooks")]},
    scopeLogs: [{logRecords: [{timeUnixNano: $t, attributes: ([
      kv("event.name"; "hook_denied"), kv("hook.script"; $s), kv("hook.why"; $w)]
      + (if $id == "" then [] else [kv("session.id"; $id)] end))}]}]}]}') || exit 0

# --max-time 5: a receiver that hangs must not leave sends piling up.
(printf 'header = "Authorization: Bearer %s"\n' "$token" |
  curl -sS -o /dev/null --max-time 5 -K - -H 'content-type: application/json' \
    --data-binary "$body" "$endpoint") </dev/null >/dev/null 2>&1 &
exit 0
