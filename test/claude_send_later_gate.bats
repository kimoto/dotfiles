#!/usr/bin/env bats

# Tests for bin/claude_send_later_gate.sh: a check-in far ahead from a long
# session is stopped; everything else passes untouched.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HANDLER="$REPO_ROOT/bin/claude_send_later_gate.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"
  mkdir -p "$HOME"
  # No telemetry leaves a test.
  unset TELEMETRY_INGEST_TOKEN TELEMETRY_URL
  unset CLAUDE_SEND_LATER_MAX_MINUTES CLAUDE_SEND_LATER_MIN_TOKENS
  TRANSCRIPT="$TMP/t.jsonl"
  : >"$TRANSCRIPT"
}

teardown() {
  rm -rf "$TMP"
}

# Append a main-chain assistant turn whose input totals $1 tokens.
turn() {
  printf '%s"cache_read_input_tokens":%d%s\n' \
    '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":1,' \
    "$(( $1 - 1 ))" ',"cache_creation_input_tokens":0,"output_tokens":5}}}' >>"$TRANSCRIPT"
}

# gate <tool_input JSON>
gate() {
  jq -cn --arg t "$TRANSCRIPT" --argjson i "$1" \
    '{hook_event_name:"PreToolUse", session_id:"s-1", transcript_path:$t,
      tool_name:"mcp__claude-code-remote__send_later", tool_input:$i}' >"$TMP/p.json"
  run sh -c "'$HANDLER' <'$TMP/p.json'"
}

# The hook reads times with GNU date, as the cloud image has; skip elsewhere.
gnu_date() {
  date -d @0 +%s >/dev/null 2>&1 || skip "needs GNU date"
}

# A bracketed zone is read from tzdata, which the cloud image has; skip elsewhere.
tzdata() {
  [ -f /usr/share/zoneinfo/Asia/Tokyo ] || skip "needs tzdata"
}

# Let through untouched: no decision printed, and no crash either.
passed() {
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

denied() {
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null
}

@test "a far check-in from a long session is stopped, naming the fresh-session way" {
  turn 240000
  gate '{"delay_minutes":480,"initiation":"own_followup","message":"x"}'
  denied
  printf '%s' "$output" | jq -e '.hookSpecificOutput.permissionDecisionReason
    | contains("create_trigger") and contains("240k")' >/dev/null
}

@test "a check-in inside the cache's hour passes" {
  turn 240000
  gate '{"delay_minutes":45,"initiation":"own_followup","message":"x"}'
  [ "$status" -eq 0 ]
  passed
}

@test "a short session passes" {
  turn 120000
  gate '{"delay_minutes":480,"initiation":"own_followup","message":"x"}'
  [ "$status" -eq 0 ]
  passed
}

@test "a check-in with no initiation passes" {
  turn 240000
  gate '{"delay_minutes":480,"message":"x"}'
  [ "$status" -eq 0 ]
  passed
}

@test "a check-in the person asked for passes" {
  turn 240000
  gate '{"delay_minutes":480,"initiation":"human_request","message":"x"}'
  passed
  gate '{"delay_minutes":480,"initiation":"human_schedule","message":"x"}'
  passed
}

@test "an at with a bracketed zone counts its distance" {
  tzdata
  gnu_date
  turn 240000
  at=$(TZ=Asia/Tokyo date -d '+1 day' +%Y-%m-%dT%H:%M:00)
  gate "{\"at\":\"$at[Asia/Tokyo]\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  denied
  near=$(TZ=Asia/Tokyo date -d '+20 minutes' +%Y-%m-%dT%H:%M:00)
  gate "{\"at\":\"$near[Asia/Tokyo]\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  passed
}

@test "an RFC 3339 at counts its distance" {
  gnu_date
  turn 240000
  at=$(date -u -d '+3 hours' +%Y-%m-%dT%H:%M:00Z)
  gate "{\"at\":\"$at\",\"initiation\":\"own_initiative\",\"message\":\"x\"}"
  denied
}

@test "an at with a numeric offset counts; one with no zone at all passes" {
  gnu_date
  tzdata
  turn 240000
  at=$(TZ=Asia/Tokyo date -d '+3 hours' +%Y-%m-%dT%H:%M:00+09:00)
  gate "{\"at\":\"$at\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  denied
  bare=$(date -d '+3 hours' +%Y-%m-%dT%H:%M:00)
  gate "{\"at\":\"$bare\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  passed
}

@test "part of a minute past the hour counts as past it" {
  gnu_date
  turn 240000
  at=$(date -u -d '+60 minutes 30 seconds' +%Y-%m-%dT%H:%M:%SZ)
  gate "{\"at\":\"$at\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  denied
}

@test "what it cannot read lets the call through" {
  turn 240000
  gate '{"at":"next tuesday-ish","initiation":"own_followup","message":"x"}'
  passed
  : >"$TRANSCRIPT"
  gate '{"delay_minutes":480,"initiation":"own_followup","message":"x"}'
  passed
}

@test "the cloud settings run it before send_later, under any server name" {
  jq -e '.hooks.PreToolUse[] | select(.matcher == "^mcp__.*__send_later$")
    | .hooks[].command | select(contains("claude_send_later_gate.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json" >/dev/null
}

@test "exactly an hour ahead still passes; exactly 150K is long enough to stop" {
  turn 240000
  gate '{"delay_minutes":60,"initiation":"own_followup","message":"x"}'
  passed
  turn 150000
  gate '{"delay_minutes":61,"initiation":"own_followup","message":"x"}'
  denied
}

@test "the limits are configurable" {
  turn 240000
  CLAUDE_SEND_LATER_MAX_MINUTES=600 gate '{"delay_minutes":480,"initiation":"own_followup","message":"x"}'
  passed
  CLAUDE_SEND_LATER_MIN_TOKENS=300000 gate '{"delay_minutes":480,"initiation":"own_followup","message":"x"}'
  passed
}

@test "delay_minutes wins over at, and a time already past passes" {
  gnu_date
  turn 240000
  far=$(date -u -d '+5 hours' +%Y-%m-%dT%H:%M:00Z)
  gate "{\"delay_minutes\":10,\"at\":\"$far\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  passed
  past=$(date -u -d '-5 hours' +%Y-%m-%dT%H:%M:00Z)
  gate "{\"at\":\"$past\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  passed
}

@test "a zone date does not know is not read as UTC" {
  gnu_date
  turn 240000
  at=$(date -u -d '+3 hours' +%Y-%m-%dT%H:%M:00)
  gate "{\"at\":\"$at[Asia/Tokio]\",\"initiation\":\"own_followup\",\"message\":\"x\"}"
  passed
}

@test "only PreToolUse is judged" {
  turn 240000
  jq -cn --arg t "$TRANSCRIPT" '{hook_event_name:"PostToolUse", session_id:"s-1", transcript_path:$t,
    tool_input:{delay_minutes:480, initiation:"own_followup", message:"x"}}' >"$TMP/p.json"
  run sh -c "'$HANDLER' <'$TMP/p.json'"
  passed
}

@test "decimal delays round up to whole minutes" {
  turn 240000
  gate '{"delay_minutes":120.0,"initiation":"own_followup"}'
  denied
  [[ "$output" == *"120 分後"* ]]
  gate '{"delay_minutes":90.5,"initiation":"own_followup"}'
  denied
  [[ "$output" == *"91 分後"* ]]
}
