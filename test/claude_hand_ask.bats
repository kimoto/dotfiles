#!/usr/bin/env bats

# Tests for bin/claude_hand_ask.sh: each kind of hand a message asks for is
# sent once as hand_ask, a decision card is always decide, a message that asks
# for nothing sends nothing, and the message itself never reaches the send.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HOOK="$REPO_ROOT/bin/claude_hand_ask.sh"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/bin"
  # Each send appends its body, so several kinds from one message all show.
  cat >"$TMP/bin/curl" <<'SH'
#!/bin/bash
for a in "$@"; do [[ $a == '{'* ]] && printf '%s\n' "$a" >>"$SENT.bodies"; done
cat >>"$SENT.stdin"
SH
  chmod +x "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" SENT="$TMP/sent"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  unset OTEL_EXPORTER_OTLP_LOGS_ENDPOINT
}

teardown() {
  rm -rf "$TMP"
}

# hook <tool> <text> [<sends expected>]: run it as Claude Code would, wait for
# the detached sends, then collect the kinds sent.
hook() {
  payload=$(jq -cn --arg t "$1" --arg x "$2" '{hook_event_name: "PreToolUse", session_id: "s-1",
    tool_name: $t, tool_input: {text: $x}}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$HOOK"
  # Process start-up is slow on Windows runners: wait for the count, up to 10 s.
  for _ in $(seq 1 100); do
    [ "$(cat "$SENT.bodies" 2>/dev/null | grep -c .)" -ge "${3:-0}" ] && break
    sleep 0.1
  done
  kinds=$( [ -e "$SENT.bodies" ] && jq -r '.resourceLogs[0].scopeLogs[0].logRecords[0].attributes[]
    | select(.key == "hook.kind") | .value.stringValue' "$SENT.bodies" | tr -d '\r' | sort | tr '\n' ' ' || true)
}

@test "each kind a message asks for is sent once" {
  hook mcp__hearthbot__post_message "Mac で1行貼ってください。そのあと許可して、もう一度貼って。" 2
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$kinds" = "paste permission " ]
}

@test "a decision card is a decide, plus what it asks for" {
  hook mcp__hearthbot__request_decision "マージしてよいですか" 2
  [ "$kinds" = "decide merge " ]
}

@test "a message that asks for no hand sends nothing" {
  hook mcp__hearthbot__post_message "調べた結論です。アクセシビリティの設定は既に有効で、記録はどこにも残っていません。"
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.bodies" ]
}

@test "the message itself never reaches the send" {
  hook mcp__hearthbot__post_message "secretword を貼って" 1
  [ -s "$SENT.bodies" ]
  ! grep -q secretword "$SENT.bodies" "$SENT.stdin"
}
