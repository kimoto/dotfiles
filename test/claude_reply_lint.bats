#!/usr/bin/env bats

# Tests for bin/claude_reply_lint.sh, the PreToolUse hook that sends back a
# project-thread reply written with a UTC time or a bare internal id. Silence
# is the allow; a deny JSON is the refusal.

setup() {
  HOOK="$BATS_TEST_DIRNAME/../bin/claude_reply_lint.sh"
}

lint() { # $1 tool name, $2 text
  jq -cn --arg n "$1" --arg t "$2" '{tool_name: $n, tool_input: {text: $t}}' | "$HOOK"
}

@test "a local time passes" {
  run lint mcp__hearthbot__post_message "15:08 に終わりました"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a Z, UTC, GMT or +00:00 time is refused, also right against Japanese" {
  for t in "06:08Zに終了" "06:08 UTC に終了" "UTC 06:08" "06:08 (GMT)" "2026-12-13T06:08:40+00:00"; do
    run lint mcp__hearthbot__post_message "$t"
    [[ "$output" == *'"permissionDecision":"deny"'* ]]
    [[ "$output" == *"local time"* ]]
  done
}

@test "an id in a link target passes, a bare one is refused" {
  run lint mcp__hearthbot__post_message "見て [Fix Safari](#cmsg_0123456789ab)"
  [ -z "$output" ]
  run lint mcp__hearthbot__post_message "停止trig_0123456789ab"
  [[ "$output" == *trig_0123456789ab* ]]
}

@test "an id inside a bare URL passes" {
  run lint mcp__hearthbot__post_message "詳細: https://claude.ai/code/session_0123456789ab"
  [ -z "$output" ]
}

@test "a fenced block is quoted, not the agent's words" {
  run lint mcp__hearthbot__post_message $'ログ:\n```\n06:08Z trig_0123456789ab started\n```'
  [ -z "$output" ]
}

@test "options given as plain strings are still read" {
  run "$HOOK" <<<'{"tool_name":"mcp__x__request_decision","tool_input":{"question":"06:00Z ok?","options":["a","b"]}}'
  [[ "$output" == *deny* ]]
}

@test "a renamed server is still linted" {
  run lint mcp__0f1e2d__post_message "06:08Z"
  [[ "$output" == *deny* ]]
}

@test "quoted code is not the agent's words" {
  run lint mcp__hearthbot__post_message 'ログは `06:08Z trig_0123456789ab`'
  [ -z "$output" ]
}

@test "decision cards are read too" {
  card='{"question":"q","options":[{"label":"a","consequence":"06:00Z に走る"}]}'
  run "$HOOK" <<<"{\"tool_name\":\"mcp__hearthbot__request_decision\",\"tool_input\":$card}"
  [[ "$output" == *deny* ]]
}

@test "other tools are left alone" {
  run lint Bash "06:08Z trig_0123456789ab"
  [ -z "$output" ]
}
