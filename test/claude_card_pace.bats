#!/usr/bin/env bats

# Tests for bin/claude_card_pace.sh: a second decision card soon after the
# first is stopped once; the retry, a later card and another session pass.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HANDLER="$REPO_ROOT/bin/claude_card_pace.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
  mkdir -p "$HOME"
  # No telemetry leaves a test.
  unset TELEMETRY_INGEST_TOKEN TELEMETRY_URL CLAUDE_CARD_PACE_SECONDS
}

teardown() {
  rm -rf "$TMP"
}

# card <session>: one request_decision call, as Claude Code would send it.
card() {
  jq -cn --arg s "$1" '{hook_event_name:"PreToolUse", session_id:$s,
    tool_name:"mcp__hearthbot__request_decision", tool_input:{question:"q"}}' >"$TMP/p.json"
  run sh -c "'$HANDLER' <'$TMP/p.json'"
}

# Let through untouched: no decision printed, and no crash either.
passed() {
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

stopped() {
  [ "$status" -eq 0 ] &&
    [ "$(jq -r .hookSpecificOutput.permissionDecision <<<"$output" | tr -d '\r')" = deny ]
}

@test "the first card passes, the second is stopped once, its retry passes" {
  card s-1
  passed
  card s-1
  stopped
  card s-1
  passed
}

@test "the card after a retry is stopped again" {
  card s-1
  card s-1
  card s-1
  card s-1
  stopped
}

@test "a card after the window passes" {
  card s-1
  echo "$(($(date +%s) - 1801))" >"$XDG_STATE_HOME/claude-card-pace/s-1"
  card s-1
  passed
}

@test "a last card in the future lets the card through" {
  card s-1
  echo "$(($(date +%s) + 600))" >"$XDG_STATE_HOME/claude-card-pace/s-1"
  card s-1
  passed
}

@test "a window that is not a number falls back to the default" {
  export CLAUDE_CARD_PACE_SECONDS=30m
  card s-1
  echo "$(($(date +%s) - 1801))" >"$XDG_STATE_HOME/claude-card-pace/s-1"
  card s-1
  passed
}

@test "another session's card does not count" {
  card s-1
  card s-2
  passed
}

@test "a session id that is not a plain name writes nothing" {
  card ../../x
  passed
  [ ! -e "$XDG_STATE_HOME/claude-card-pace" ]
}

@test "state that cannot be written lets every card through" {
  echo file >"$TMP/state"
  card s-1
  passed
  card s-1
  passed
}

@test "settings-cloud.json runs it on decision cards only" {
  run jq -r '.hooks.PreToolUse[]
    | select(any(.hooks[]; .command | contains("claude_card_pace.sh"))) | .matcher' \
    "$REPO_ROOT/claudecode/settings-cloud.json"
  [ "$output" = '^mcp__hearthbot__request_decision$' ]
}
