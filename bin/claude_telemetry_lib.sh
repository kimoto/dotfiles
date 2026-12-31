#!/bin/bash
# Sourced by the Claude Code hooks that tell the owner's telemetry receiver
# something Claude Code's own events cannot: one OTLP log event, sent detached.
#
# telemetry_send <event> <session-id> [<hook.key> <value>]...
#   The caller vets every value: only short fixed words or hashes, never a
#   command, a prompt or a message. A session id that is not plain is dropped.
#
# Sends only where the receiver is set up (TELEMETRY_INGEST_TOKEN, and
# TELEMETRY_URL); elsewhere it does nothing. The generic OTLP endpoint
# variable is not read: any tool or repo setting can point it elsewhere, and
# the ingest token goes wherever the endpoint says. The send runs detached
# with every descriptor closed, so the hook returns at once and Claude Code is
# not left waiting on a held pipe. A caller that must know whether it arrived
# waits on $!, the send, which fails when the receiver refused it.
# ⚠️ The token goes to curl on stdin, never in argv (security.md).

telemetry_send() {
  local event=$1 session=$2 token=${TELEMETRY_INGEST_TOKEN:-} endpoint="" body
  shift 2
  [[ $session =~ ^[A-Za-z0-9_-]{1,64}$ ]] || session=""
  [ -z "${TELEMETRY_URL:-}" ] || endpoint="${TELEMETRY_URL%/}/v1/logs"
  [ -n "$token" ] && [ -z "${TELEMETRY_URL:-}" ] && [ -n "${OTEL_EXPORTER_OTLP_LOGS_ENDPOINT:-}" ] &&
    echo "$0: TELEMETRY_URL is not set, so nothing is sent (OTEL_EXPORTER_OTLP_LOGS_ENDPOINT is not used)" >&2
  [ -n "$token" ] && [[ $endpoint == https://* ]] || return 0
  # The token is written into a curl config line, where a quote, a backslash or a line break would break it.
  [[ $token != *[\"\\$'\n\r']* ]] || return 0
  command -v jq >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 || return 0

  # The receiver keeps hook.* keys only from service.name claude-hooks.
  body=$(jq -cn --arg e "$event" --arg id "$session" --arg t "$(date +%s)000000000" '
    def kv($k; $v): {key: $k, value: {stringValue: $v}};
    ($ARGS.positional | [range(0; length; 2) as $i | kv(.[$i]; .[$i + 1])]) as $own
    | {resourceLogs: [{resource: {attributes: [kv("service.name"; "claude-hooks")]},
      scopeLogs: [{logRecords: [{timeUnixNano: $t, attributes: ([kv("event.name"; $e)] + $own
        + (if $id == "" then [] else [kv("session.id"; $id)] end))}]}]}]}' --args "$@") || return 0

  # --max-time 5: a receiver that hangs must not leave sends piling up.
  # The key rides in x-ingest-key too: through a cloud environment that holds a network secret
  # for the receiver, the sender's own Authorization does not arrive.
  (printf 'header = "Authorization: Bearer %s"\nheader = "x-ingest-key: %s"\n' "$token" "$token" |
    curl -sS --fail -o /dev/null --max-time 5 -K - -H 'content-type: application/json' \
      --data-binary "$body" "$endpoint") </dev/null >/dev/null 2>&1 &
  return 0
}
