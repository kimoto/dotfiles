#!/usr/bin/env bats

# Tests for bin/claude_auto_merge_check.sh, the Stop hook that holds a turn
# once when the session opened a PR without auto-merge. gh is a stub that
# answers from files, so each test says what GitHub would report.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HOOK="$REPO_ROOT/bin/claude_auto_merge_check.sh"
  TMP="$(mktemp -d)"
  unset CLAUDE_CODE_REMOTE
  mkdir -p "$TMP/bin"
  # The stub prints $TMP/gh/<path with / as _> for `gh api <path> --jq …`.
  cat >"$TMP/bin/gh" <<EOF
#!/bin/sh
f="$TMP/gh/\$(printf '%s' "\$2" | tr / _)"
echo "\$2" >>"$TMP/calls"
[ -f "\$f" ] && cat "\$f" || exit 1
EOF
  chmod +x "$TMP/bin/gh"
  mkdir -p "$TMP/gh"
  export PATH="$TMP/bin:$PATH"
  T="$TMP/transcript.jsonl"
  export XDG_STATE_HOME="$TMP/state"
  echo me >"$TMP/gh/user"
}

teardown() {
  rm -rf "$TMP"
}

URL="https://github.com/o/r/pull/7"
NOW="2026-12-17T01:00"

# One tool call and its result, as the transcript records them.
call() {
  use "$1" Bash "$(jq -cn --arg c "$2" '{command: $c}')"
  result "$1" "$(jq -cn --arg o "$3" '$o')"
}

use() { # id name input-json
  jq -cn --arg id "$1" --arg n "$2" --argjson i "$3" \
    --arg ts "${TS-2026-12-17T01:00:00.000Z}" \
    '{type: "assistant", timestamp: $ts, message: {content: [{type: "tool_use", id: $id, name: $n, input: $i}]}}' >>"$T"
}

result() { # id content-json
  jq -cn --arg id "$1" --argjson o "$2" \
    '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $id, content: $o}]}}' >>"$T"
}

github() { # state merged auto_merge draft, allow_auto_merge, [review-required], [author], [created]
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${6:-false}" "${7:-me}" "${8:-$NOW}" \
    >"$TMP/gh/repos_o_r_pulls_7"
  printf '%s\n' "$5" >"$TMP/gh/repos_o_r"
}

run_hook() {
  run bash -c "printf '%s' \"\$1\" | '$HOOK'" _ \
    "$(jq -cn --arg t "$T" --argjson a "${1:-false}" --arg s "${SESSION-s1}" \
      '{transcript_path: $t, stop_hook_active: $a, session_id: $s}')"
}

@test "a PR opened through gh api without auto-merge holds the turn, naming it" {
  call t1 "gh api repos/o/r/pulls -f title=x -f head=b -f base=main" "{\"html_url\": \"$URL\"}"
  github open false false false true
  run_hook
  [ "$status" -eq 0 ]
  [ "$(jq -r .decision <<<"$output")" = block ]
  [[ "$(jq -r .reason <<<"$output")" == *"$URL"* ]]
}

@test "a cloud session is told the ccr endpoint" {
  call t1 "gh api -X POST repos/o/r/pulls --input body.json" "$URL"
  github open false false false true
  CLAUDE_CODE_REMOTE=true run_hook
  [[ "$(jq -r .reason <<<"$output")" == *"ccr/auto_merge"* ]]
}

@test "auto-merge already on lets the turn end" {
  call t1 "gh pr create --fill" "$URL"
  github open false true false true
  run_hook
  [ -z "$output" ]
}

@test "a repo that does not allow auto-merge lets the turn end" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false false
  run_hook
  [ -z "$output" ]
}

@test "a merged or draft PR lets the turn end" {
  call t1 "gh pr create --fill" "$URL"
  github open false false true true
  run_hook
  [ -z "$output" ]
  github closed true false false true
  run_hook
  [ -z "$output" ]
}

@test "a PR is held once a session; later turns and settled PRs skip GitHub" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  run_hook
  [ -z "$output" ]
  rm "$TMP/gh/repos_o_r_pulls_7" # a call to GitHub now fails; the hook must not need one
  run_hook
  [ -z "$output" ]
  github open false false false true
  SESSION=s2 run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a PR only read, not created, is not checked" {
  call t1 "gh api repos/o/r/pulls/7" "{\"html_url\": \"$URL\"}"
  call t2 "gh api repos/o/r/pulls?state=open" "$URL"
  call t3 "gh api repos/o/r/pulls -X GET -f state=open --jq '.[].html_url'" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "the second stop of a turn is never held, so it cannot loop" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook true
  [ -z "$output" ]
}

@test "a PR opened through an MCP tool is checked too" {
  use m1 mcp__github__create_pull_request '{}'
  result m1 "$(jq -cn --arg o "$URL" '[{type: "text", text: $o}]')"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

count() { # how many registered commands contain $1
  jq --arg s "$1" '[.hooks[][]?.hooks[]? | select(.command | contains($s))] | length' "$HOME/.claude/settings.json"
}

@test "the installer registers it on Stop next to the PR reminder, and removes both" {
  export HOME="$TMP/home"
  mkdir -p "$HOME"
  "$REPO_ROOT/bin/install_claude_pr_hooks.sh"
  jq -e '.hooks.Stop[].hooks[].command | select(contains("claude_auto_merge_check.sh"))' \
    "$HOME/.claude/settings.json" >/dev/null
  "$REPO_ROOT/bin/install_claude_pr_hooks.sh"
  [ "$(count claude_auto_merge_check.sh)" -eq 1 ]
  "$REPO_ROOT/bin/install_claude_pr_hooks.sh" --uninstall
  [ "$(count claude_)" -eq 0 ]
}

@test "the cloud settings run it on Stop" {
  jq -e '.hooks.Stop[].hooks[].command | select(contains("claude_auto_merge_check.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json" >/dev/null
}

@test "a PR labelled review: required is left for the owner" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true true
  run_hook
  [ -z "$output" ]
}

@test "a PR printed before a create, but created before it, is not held" {
  call t1 "gh pr view 3 --json url && gh pr create --fill" "https://github.com/o/r/pull/3 $URL"
  github open false false false true
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-01T00:00\n' >"$TMP/gh/repos_o_r_pulls_3" # older
  run_hook
  [[ "$(jq -r .reason <<<"$output")" == *"$URL"* ]]
  [[ "$(jq -r .reason <<<"$output")" != *"pull/3"* ]]
}

@test "a create after ; or && with no space, or as gh pr new, is caught" {
  call t1 "true;gh pr create --fill" "$URL"
  call t2 "make &&gh pr new --fill" "https://github.com/o/r/pull/8"
  github open false false false true
  cp "$TMP/gh/repos_o_r_pulls_7" "$TMP/gh/repos_o_r_pulls_8"
  run_hook
  [[ "$(jq -r .reason <<<"$output")" == *pull/7* && "$(jq -r .reason <<<"$output")" == *pull/8* ]]
}

@test "gh api creates right after && or ; are caught too" {
  call t1 "make&&gh api repos/o/r/pulls -f title=x -f head=b -f base=main" "$URL"
  call t2 "true;gh api graphql -f query='mutation{createPullRequest(input:{})}'" "https://github.com/o/r/pull/8"
  github open false false false true
  cp "$TMP/gh/repos_o_r_pulls_7" "$TMP/gh/repos_o_r_pulls_8"
  run_hook
  [[ "$(jq -r .reason <<<"$output")" == *pull/7* && "$(jq -r .reason <<<"$output")" == *pull/8* ]]
}

@test "a broken line in the transcript does not hide a later create" {
  echo '{"type": "user", "message": {' >>"$T"
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "lookups stop once the time budget is spent, and nothing is settled" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  CLAUDE_AUTO_MERGE_BUDGET=0 run_hook
  [ -z "$output" ]
  ! grep -q pulls/7 "$TMP/calls"
  [ -z "$(cat "$XDG_STATE_HOME"/claude-auto-merge/* 2>/dev/null)" ]
}

@test "a create with -ftitle= is caught, and a non-string command does not stop the scan" {
  use x1 Other '{"command": ["not", "a", "string"]}'
  call t1 "gh api repos/o/r/pulls -ftitle=x -fhead=b -fbase=main" "$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a failed repo lookup is asked again next turn, not settled" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  rm "$TMP/gh/repos_o_r"
  run_hook
  [ -z "$output" ]
  printf 'true\n' >"$TMP/gh/repos_o_r"
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "settled PRs are skipped before any lookup is spent on them" {
  mkdir -p "$XDG_STATE_HOME/claude-auto-merge"
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  # Eight newer settled drafts: looked up, they would take every slot.
  for n in 0 1 2 3 4 5 6 7; do
    call "s$n" "gh pr create --draft --fill" "https://github.com/o/r/pull/10$n"
    printf 'open\tfalse\tfalse\ttrue\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_10$n"
    printf 'https://github.com/o/r/pull/10%s\n' "$n" >>"$XDG_STATE_HOME/claude-auto-merge/s1"
  done
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "an unwritable state dir still checks, once a turn" {
  call t1 "gh  pr  create --fill" "$URL"
  github open false false false true
  printf 'x' >"$TMP/state"
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}


@test "a refused create with CRLF output does not check the PR that exists" {
  call t1 "gh pr create --fill" "a pull request for branch \"b\" into branch \"main\" already exists:"$'\r\n'"$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "a create refused because the branch has a PR does not check that PR" {
  call t1 "gh pr create --fill" "a pull request for branch \"b\" into branch \"main\" already exists:
$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "a PR made in the same loop as a refused create is still checked" {
  call t1 "for b in a c; do gh pr create --head \$b --fill; done" \
    "a pull request for branch \"a\" into branch \"main\" already exists:
https://github.com/o/r/pull/3
$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a read of pulls piped into awk -F is not a create" {
  call t1 "gh api repos/o/r/pulls --jq '.[].html_url' | awk -F/ '{print}'" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "without a session id nothing is settled, so no session skips another's PR" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  SESSION="" run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  SESSION="" run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  [ -z "$(ls -A "$XDG_STATE_HOME/claude-auto-merge" 2>/dev/null)" ]
}

@test "a read with --method=GET, or piped into grep and cut, is not a create" {
  call t1 "gh api repos/o/r/pulls --method=GET -f state=open" "$URL"
  call t2 "gh api repos/o/r/pulls | grep -F b | cut -f1" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "eight older drafts do not crowd out the PR opened last" {
  for n in 0 1 2 3 4 5 6 7; do
    call "d$n" "gh pr create --draft --fill" "https://github.com/o/r/pull/10$n"
    printf 'open\tfalse\tfalse\ttrue\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_10$n"
  done
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a PR opened through a GraphQL createPullRequest is checked" {
  call t1 "gh api graphql -f query='mutation { createPullRequest(input: {}) { pullRequest { url } } }'" \
    "{\"data\":{\"createPullRequest\":{\"pullRequest\":{\"url\":\"$URL\"}}}}"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a gh api create with single-quoted fields is caught" {
  call t1 "gh api repos/o/r/pulls -f 'title=x' -f 'head=b' -f 'base=main'" "{\"html_url\": \"$URL\"}"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a command that only mentions createPullRequest is not a create" {
  call t1 "grep -rn createPullRequest notes.md" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}


@test "two PRs in one repo ask for the repo once" {
  call t1 "gh pr create --fill" "https://github.com/o/r/pull/8"
  call t2 "cd sub && gh pr create --fill" "$URL"
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_8"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  [ "$(grep -cx repos/o/r "$TMP/calls")" = 1 ]
}

@test "a ready PR is checked by the next turn even after more drafts than the cap" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  for n in 0 1 2 3 4 5 6 7 8; do
    call "d$n" "gh pr create --draft --fill" "https://github.com/o/r/pull/10$n"
    printf 'open\tfalse\tfalse\ttrue\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_10$n"
  done
  run_hook
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "common shapes of a create are caught" {
  for c in 'url=$(gh pr create --fill) && echo "$url"' 'if gh pr create --fill; then :; fi' \
    'timeout 60 gh pr create --fill' 'gh api -X post repos/o/r/pulls --input b.json' \
    $'make push\ngh pr create --fill' 'env GH_REPO=o/r /usr/bin/gh pr create --fill' \
    'Q="mutation { createPullRequest(input: {}) { pullRequest { url } } }"; gh api graphql -f query="$Q"' \
    $'echo "it\'s done" && gh pr create --fill --title \'x\'' \
    "gh api 'repos/o/r/pulls' -f title=x -f head=b -f base=main" \
    "gh api repos/o/r/pulls --jq '.html_url // .message | tostring' --input body.json"; do
    : >"$T"
    rm -rf "$XDG_STATE_HOME"
    call t1 "$c" "$URL"
    github open false false false true
    run_hook
    [ "$(jq -r .decision <<<"$output")" = block ] || { echo "missed: $c"; return 1; }
  done
}

@test "a lowercase or quoted GET is not a create" {
  call t1 "gh api repos/o/r/pulls -X get -f state=open" "$URL"
  call t2 "gh api -X 'GET' repos/o/r/pulls -f state=open" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "a repo setting the token cannot read is asked again, not settled" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false null
  run_hook
  [ -z "$output" ]
  printf 'true\n' >"$TMP/gh/repos_o_r"
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a draft that became ready leaves the drafts list" {
  mkdir -p "$XDG_STATE_HOME/claude-auto-merge"
  echo "$URL" >"$XDG_STATE_HOME/claude-auto-merge/s1.drafts"
  call t1 "gh pr create --draft --fill" "$URL"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  run grep -cxF "$URL" "$XDG_STATE_HOME/claude-auto-merge/s1.drafts"
  [ "$output" = 0 ]
}

@test "an unreadable repo setting is asked once a run" {
  call t1 "gh pr create --fill" "https://github.com/o/r/pull/8"
  call t2 "gh pr create --fill" "$URL"
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_8"
  github open false false false null
  run_hook
  [ -z "$output" ]
  [ "$(grep -cx repos/o/r "$TMP/calls")" = 1 ]
}

@test "a PR JSON cut short is read by its own html_url, not a PR its body quotes" {
  call t1 "gh api repos/o/r/pulls -f title=x -f head=b -f base=main" \
    "{\"html_url\": \"$URL\", \"body\": \"follows https://github.com/o/r/pull/3 and"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
  [[ "$output" == *pull/7* ]]
}

@test "every PR a loop of creates printed is checked" {
  call t1 "for b in a c; do gh pr create --head \$b --fill; done" "https://github.com/o/r/pull/8
$URL"
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_8"
  github open false false false true
  run_hook
  [[ "$output" == *pull/8* && "$output" == *pull/7* ]]
}

@test "a PR read before a create in one command is not taken for it" {
  call t1 "gh api repos/o/r/pulls/3 && gh pr create --fill" "{\"html_url\": \"https://github.com/o/r/pull/3\"}
$URL"
  github open false false false true
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-01T00:00\n' >"$TMP/gh/repos_o_r_pulls_3" # older
  run_hook
  [[ "$output" == *pull/7* && "$output" != *pull/3* ]]
}

@test "a check then a create in one command is still a create" {
  call t1 "gh api repos/o/r/pulls -X GET -f head=o:b --jq length; gh api repos/o/r/pulls -f title=x -f head=b" \
    "0
{\"html_url\": \"$URL\"}"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "state files over a month old are removed" {
  mkdir -p "$XDG_STATE_HOME/claude-auto-merge"
  touch -t 202001010000 "$XDG_STATE_HOME/claude-auto-merge/old"
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook
  [ ! -e "$XDG_STATE_HOME/claude-auto-merge/old" ]
}

@test "a PR another account opened is never held" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true false someone-else
  run_hook
  [ -z "$output" ]
}


@test "an MCP review of a PR is not a create" {
  use t1 create_pull_request_review '{"pullNumber": 7}'
  result t1 "$(jq -cn --arg u "$URL#pullrequestreview-1" '{html_url: $u}' | jq -Rs .)"
  github open false false false true
  run_hook
  [ -z "$output" ]
}

@test "a loop of creates with CRLF output still checks every PR" {
  out=$(printf 'https://github.com/o/r/pull/8\r\n%s\r\n' "$URL")
  call t1 "for b in a c; do gh pr create --head \$b --fill; done" "$out"
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-17T01:00\n' >"$TMP/gh/repos_o_r_pulls_8"
  github open false false false true
  run_hook
  [[ "$output" == *pull/8* && "$output" == *pull/7* ]]
}

@test "a PR created well before the create that printed it is not held" {
  call t1 "gh pr view 3 --json url -q .url; gh pr create --fill" "https://github.com/o/r/pull/3
$URL"
  printf 'open\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-01T00:00\n' >"$TMP/gh/repos_o_r_pulls_3"
  github open false false false true false me 2026-12-17T01:31
  run_hook
  [[ "$output" == *pull/7* && "$output" != *pull/3* ]]
}

@test "when the account cannot be read, nothing is held" {
  call t1 "gh pr create --fill" "$URL"
  github open false false false true
  rm "$TMP/gh/user"
  run_hook
  [ -z "$output" ]
}

@test "a PR another session opened earlier is not held" {
  call t1 "gh pr list --json url -q '.[].url'; gh pr create --fill" "https://github.com/o/r/pull/20
$URL"
  printf 'open	false	false	false	false	me	2026-12-17T00:40
' >"$TMP/gh/repos_o_r_pulls_20"
  github open false false false true
  run_hook
  [[ "$output" == *pull/7* && "$output" != *pull/20* ]]
}

@test "URLs a new PR quotes do not take its lookups" {
  quoted=$(for n in 1 2 3 4 5 6 7 8 9; do printf 'https://github.com/o/r/pull/%s ' "$n"; done)
  body="{\"html_url\": \"$URL\", \"body\": \"$quoted\"}"
  call t1 "gh api repos/o/r/pulls -f title=x -f head=b -f base=main" "$body"
  github open false false false true
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a PR printed again by a later create keeps its own create time" {
  call t1 "gh pr create --fill" "$URL"
  TS=2026-12-17T01:30:00.000Z call t2 "gh pr list; gh pr create --head other" "$URL
https://github.com/o/r/pull/8"
  printf 'closed\tfalse\tfalse\tfalse\tfalse\tme\t2026-12-17T01:30\n' >"$TMP/gh/repos_o_r_pulls_8"
  github open false false false true
  run_hook
  [[ "$output" == *pull/7* ]]
}

@test "a local clock minutes ahead of GitHub does not lose the PR" {
  TS=2026-12-17T01:08:02.000Z call t1 "gh pr create --fill" "$URL"
  github open false false false true false me 2026-12-17T01:00
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a create sent just after midnight on the 1st still dates its PR" {
  TS=2026-03-01T00:00:30.000Z call t1 "gh pr create --fill" "$URL"
  github open false false false true false me 2026-02-28T23:59
  run_hook
  [ "$(jq -r .decision <<<"$output")" = block ]
}

@test "a create with no time is asked about again, not settled" {
  TS="" call t1 "gh pr create --fill" "$URL"
  github open false false false true
  run_hook
  [ -z "$output" ]
  run grep -c pull "$XDG_STATE_HOME/claude-auto-merge/s1"
  [ "$output" = 0 ]
}
