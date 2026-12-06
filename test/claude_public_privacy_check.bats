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
  REPO="$TMP/repo"
  git init -q "$REPO"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
}

teardown() {
  rm -rf "$TMP"
}

# call <tool> <command> [session]: run the hook on one shell call in $REPO.
call() {
  jq -cn --arg t "$1" --arg c "$2" --arg s "${3:-s1}" --arg d "$REPO" \
    '{hook_event_name: "PreToolUse", session_id: $s, cwd: $d, tool_name: $t, tool_input: {command: $c}}' |
    "$CHECK"
}

# mcp <tool> <body>: run the hook on one MCP call in $REPO.
mcp() {
  jq -cn --arg t "$1" --arg b "$2" --arg d "$REPO" \
    '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: $t,
      tool_input: {owner: "o", repo: "r", body: $b}}' |
    "$CHECK"
}

# described <description>: run the hook on `git push` with that description.
described() {
  jq -cn --arg d "$REPO" --arg w "$1" \
    '{session_id: "s1", cwd: $d, tool_name: "Bash", tool_input: {command: "git push", description: $w}}' |
    "$CHECK"
}

stopped() { [ "$status" -eq 0 ] && grep -q '"permissionDecision":"deny"' <<<"$output"; }
passed() { [ "$status" -eq 0 ] && [ -z "$output" ]; }

# each_stopped <tool> <command>...: every command is stopped on its first run.
each_stopped() {
  local t=$1 c
  shift
  for c in "$@"; do
    run call "$t" "$c"
    stopped || { echo "not stopped: $c"; return 1; }
  done
}

@test "a push is stopped once, then the same push passes" {
  run call Bash "git push -u origin HEAD"
  stopped
  grep -q 'fresh subagent' <<<"$output"
  run call Bash "git push -u origin HEAD"
  passed
}

@test "the same push after a new commit is stopped again" {
  run call Bash "git push"
  stopped
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m more
  run call Bash "git push"
  stopped
}

@test "a push after new commits on another branch is stopped again" {
  git -C "$REPO" branch feat
  run call Bash "git push origin feat"
  stopped
  git -C "$REPO" switch -q feat
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m more
  git -C "$REPO" switch -q -
  run call Bash "git push origin feat"
  stopped
}

@test "a retry with a reworded description passes" {
  run described "Push"
  stopped
  run described "Push the branch"
  passed
}

@test "outside a git repo the stop still happens once" {
  REPO="$TMP/plain"
  mkdir -p "$REPO"
  run call Bash "git push"
  stopped
  run call Bash "git push"
  passed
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

@test "pushes are stopped however the line ends" {
  each_stopped Bash "git push" "git push;echo ok" "git push&&echo ok" "(git push)" \
    "git push>/dev/null" "gh repo sync o/fork" "git -C dir push origin main" \
    'git push && gh pr create --title t --body "b"'
}

@test "gh writes are stopped, flags anywhere" {
  each_stopped Bash "gh issue comment 3 --body x" "gh release create v1" "gh release edit v1" \
    "gh pr edit 4 --body x" "gh pr review 4 --comment -b x" "gh pr close 4" "gh issue reopen 4" \
    "gh release upload v1 f" "gh gist create f" "gh pr merge 4 --body x" "gh -R o/r issue create -t x -b y"
}

@test "gh api writes are stopped in every form" {
  each_stopped Bash "gh api repos/o/r/issues -f title=x" "gh api repos/o/r/issues -ftitle=x" \
    "gh api repos/o/r/issues -F title=x" "gh api repos/o/r/issues --field title=x" \
    "gh api repos/o/r/issues --raw-field title=x" "gh api repos/o/r/issues --input f.json" \
    "gh api -X PATCH repos/o/r/issues/1" "gh api -X post repos/o/r/issues" "gh api -X PUT x" \
    "gh api -X DELETE x" "gh api --method=POST x"
}

@test "a PowerShell git.exe push and gh.exe write are stopped" {
  each_stopped PowerShell '& "git.exe" push origin HEAD' "gh.exe pr create -t x -b y"
}

@test "reads and local commands pass" {
  local c
  for c in "git status" "git commit -m x" "gh pr view 3" "gh pr list" "gh api repos/o/r/pulls" \
    "git log --oneline" "echo github" "mygit push" "git pushy" 'gh pr list --search "create"' \
    "gh api repos/o/r/pulls | jq -f q.jq"; do
    run call Bash "$c"
    passed || { echo "stopped: $c"; return 1; }
  done
}

@test "a GitHub MCP write is stopped, and again with a new body; a read passes" {
  local t
  for t in create_pull_request add_issue_comment issue_write update_pull_request merge_pull_request \
    push_files delete_file resolve_review_thread create_thread; do
    run mcp "mcp__github__$t" one
    stopped || { echo "not stopped: $t"; return 1; }
  done
  run mcp mcp__github__create_pull_request one
  passed
  run mcp mcp__github__create_pull_request two
  stopped
  for t in get_pull_request get_pull_request_comments list_pull_request_reviews search_issues issue_read; do
    run mcp "mcp__github__$t" x
    passed || { echo "stopped: $t"; return 1; }
  done
}

@test "another tool passes" {
  run call Edit "git push"
  passed
  run mcp mcp__gitlab__create_issue x
  passed
}

@test "with no place to record the stop, the call passes" {
  # A file where the directory goes: mkdir fails even for root.
  : >"$XDG_STATE_HOME"
  run call Bash "git push"
  passed
}

@test "the installer and the cloud settings register the hook for shell and GitHub MCP calls" {
  run "$REPO_ROOT/bin/install_claude_secret_scan_hook.sh"
  [ "$status" -eq 0 ]
  local f
  for f in "$HOME/.claude/settings.json" "$REPO_ROOT/claudecode/settings-cloud.json"; do
    jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell|mcp__.*github.*")
      | .hooks[] | select(.command | contains("claude_public_privacy_check.sh"))] | length == 1' "$f" >/dev/null
  done
  run "$REPO_ROOT/bin/install_claude_secret_scan_hook.sh" --uninstall
  jq -e '.hooks.PreToolUse == null' "$HOME/.claude/settings.json" >/dev/null
}

@test "records older than a day are cleared, newer ones kept" {
  run call Bash "git push"
  stopped
  local dir="$XDG_STATE_HOME/claude-privacy-bump"
  : >"$dir/old"
  touch -t 202001010000 "$dir/old"
  : >"$dir/new"
  run call Bash "gh pr create -t x -b y"
  stopped
  [ ! -e "$dir/old" ]
  [ -e "$dir/new" ]
}
