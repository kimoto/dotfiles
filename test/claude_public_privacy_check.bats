#!/usr/bin/env bats

# Tests for bin/claude_public_privacy_check.sh: a call that may publish to
# GitHub is stopped once and the same call then passes; a read or a local
# command is never stopped.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  CHECK="$REPO_ROOT/bin/claude_public_privacy_check.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
  unset TELEMETRY_INGEST_TOKEN OTEL_EXPORTER_OTLP_LOGS_ENDPOINT TELEMETRY_URL
  mkdir -p "$HOME"
}

teardown() {
  rm -rf "$TMP"
}

# call <tool> <command> [session]: run the hook on one call.
call() {
  jq -cn --arg t "$1" --arg c "$2" --arg s "${3:-s1}" \
    '{hook_event_name: "PreToolUse", session_id: $s, tool_name: $t, tool_input: {command: $c}}' |
    "$CHECK"
}

stopped() { [ "$status" -eq 0 ] && grep -q '"permissionDecision":"deny"' <<<"$output"; }
passed() { [ "$status" -eq 0 ] && [ -z "$output" ]; }

@test "a push is stopped once, then the same push passes" {
  run call Bash "git push -u origin HEAD"
  stopped
  grep -q 'fresh subagent' <<<"$output"
  run call Bash "git push -u origin HEAD"
  passed
}

@test "a push and a PR in one line are stopped" {
  run call Bash 'git push && gh pr create --title t --body "b"'
  stopped
}

@test "a changed body is stopped again" {
  run call Bash 'gh pr create --title t --body "one"'
  stopped
  run call Bash 'gh pr create --title t --body "two"'
  stopped
}

@test "another session is stopped for the same call" {
  run call Bash "git push" s1
  stopped
  run call Bash "git push" s2
  stopped
}

@test "gh writes are stopped" {
  for c in "gh issue comment 3 --body x" "gh release create v1" "gh pr edit 4 --body x" \
    "gh api repos/o/r/issues -f title=x" "gh api -X PATCH repos/o/r/issues/1"; do
    run call Bash "$c"
    stopped || { echo "not stopped: $c"; return 1; }
  done
}

@test "reads and local commands pass" {
  for c in "git status" "git commit -m x" "gh pr view 3" "gh pr list" "gh api repos/o/r/pulls" \
    "git log --oneline" "echo github"; do
    run call Bash "$c"
    passed || { echo "stopped: $c"; return 1; }
  done
}

@test "a GitHub MCP write is stopped, a read passes" {
  run call mcp__github__create_pull_request ""
  stopped
  run call mcp__github__get_pull_request ""
  passed
}

@test "another tool passes" {
  run call Edit "git push"
  passed
}
