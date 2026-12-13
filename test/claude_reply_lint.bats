#!/usr/bin/env bats

# Tests for bin/claude_reply_lint.sh, the PreToolUse hook that sends back a
# project-thread reply written with a UTC time or a bare internal id. Silence
# is the allow; a deny JSON is the refusal.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HOOK="$REPO_ROOT/bin/claude_reply_lint.sh"
}

lint() { # $1 tool name, $2 text
  jq -cn --arg n "$1" --arg t "$2" '{tool_name: $n, tool_input: {text: $t}}' | "$HOOK"
}

refused() { run lint mcp__hearthbot__post_message "$1"; [[ "$output" == *'"permissionDecision":"deny"'* ]]; }
passed() { run lint mcp__hearthbot__post_message "$1"; [ "$status" -eq 0 ] && [ -z "$output" ]; }

@test "a local time passes, and so does a zone named as an offset" {
  passed "15:08 に終わりました"
  passed "09:00 GMT+9 に始まる"
  passed "10:00 UTC+09:00 / 10:00 GMT-08:00"
  passed "3:45 z-score を計算"
}

@test "every way of writing UTC is refused, also right against Japanese" {
  for t in "06:08Zに終了" "6:08Z" "06:08 Z" "06:08:09.123Z" "06:08 UTC に終了" "06:08 utc" \
    "UTC 06:08" "06:08 (GMT)" "06:08 UTC+0" "06:08 UTC+00:00" "2026-12-13T06:08:40+00:00" "06:08+0000"; do
    refused "$t" || { echo "passed: $t"; return 1; }
  done
  run lint mcp__hearthbot__post_message "06:08Z"
  [[ "$output" == *"local time"* ]]
}

@test "each kind of bare id is refused, an id in a link target or URL passes" {
  for t in "停止cmsg_0123456789ab" "trig_0123456789ab を止めた" "session_0123456789ab" \
    "chan_0123456789ab" "toolu_0123456789ab" "[cmsg_0123456789ab](https://example.com)"; do
    refused "$t" || { echo "passed: $t"; return 1; }
  done
  passed "見て [Fix Safari](#cmsg_0123456789ab)"
  passed "詳細: https://claude.ai/code/session_0123456789ab"
}

@test "a URL right before Japanese does not hide the id after it" {
  refused "https://x.com/aを見て。trig_0123456789ab を停止"
}

@test "identifiers that only share a prefix pass" {
  passed "session_cookie と chan_select を直した"
}

@test "a fenced block is quoted; text after it, and an unclosed fence, are checked" {
  passed $'ログ:\n```\n06:08Z trig_0123456789ab started\n```'
  refused $'```sh\nls\n```\n06:08Z に終了'
  refused $'```\n06:08Z に終了'
  passed $'````\n06:08Z trig_0123456789ab\n````'
  passed $'```json title=x\n06:08Z\n```'
}

@test "quoted code is not the agent's words" {
  passed 'ログは `06:08Z trig_0123456789ab`'
}

@test "decision cards are read, whatever shape the options take" {
  card='{"question":"q","options":[{"label":"a","consequence":"06:00Z に走る"}]}'
  run "$HOOK" <<<"{\"tool_name\":\"mcp__hearthbot__request_decision\",\"tool_input\":$card}"
  [[ "$output" == *deny* ]]
  run "$HOOK" <<<'{"tool_name":"mcp__x__request_decision","tool_input":{"question":"06:00Z ok?","options":["a","b"]}}'
  [[ "$output" == *deny* ]]
}

@test "the message being edited and attached files are not read" {
  run "$HOOK" <<<'{"tool_name":"mcp__hearthbot__edit_message",
    "tool_input":{"message_id":"cmsg_0123456789ab","text":"直しました",
    "attached_outputs":[{"ref":"trig_0123456789ab"}]}}'
  [ -z "$output" ]
}

@test "a renamed server is still linted, other tools are left alone" {
  run lint mcp__0f1e2d__post_message "06:08Z"
  [[ "$output" == *deny* ]]
  run lint Bash "06:08Z trig_0123456789ab"
  [ -z "$output" ]
}

@test "settings-cloud.json registers the hook for the four tools and runs it" {
  entry=$(jq -c '.hooks.PreToolUse[] | select(.hooks[] | (.command // "") | contains("claude_reply_lint.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json")
  [ -n "$entry" ]
  matcher=$(jq -r .matcher <<<"$entry")
  for t in post_message edit_message request_decision ask_decision; do
    [[ "mcp__hearthbot__$t" =~ ^($matcher)$ ]]
  done
  [[ ! "mcp__hearthbot__react" =~ ^($matcher)$ ]]
  # The command finds the script through ~/.claude/settings.json, as in a container.
  home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$home/.claude"
  ln -s "$REPO_ROOT/claudecode/settings-cloud.json" "$home/.claude/settings.json"
  # Git Bash copies instead of linking; settings-cloud.json only runs in a Linux container.
  [ -L "$home/.claude/settings.json" ] || skip "no symlinks here"
  cmd=$(jq -r '.hooks[0].command' <<<"$entry")
  run env HOME="$home" bash -c "$cmd" <<<'{"tool_name":"mcp__hearthbot__post_message","tool_input":{"text":"06:08Z"}}'
  [[ "$output" == *deny* ]]
}
