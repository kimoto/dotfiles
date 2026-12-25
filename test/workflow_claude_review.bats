#!/usr/bin/env bats

# Tests for .github/workflows/claude-review.yml: a PR the owner reads must not
# turn green without a review of its whole diff.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export DATA="$BATS_TEST_TMPDIR"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # Answers from files, through the real --jq filter; DOWN names the call that fails.
  cat >"$BATS_TEST_TMPDIR/bin/gh" <<'EOF'
#!/bin/bash
filter=.
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    -X) method=$2; shift ;;
    body=*) body=${1#body=} ;;
    repos/*/compare/01dba5e...*) file=compare_old ;;
    repos/*/compare/*) file=compare ;;
    repos/*/check-runs*) file=checks ;;
    repos/*/contents/*) file=contents ;;
    repos/*/issues/comments/1) file=standing ;;
    repos/*/comments) file=comments ;;
    repos/*/reviews) file=reviews ;;
    repos/*/pulls/7) file=pr ;;
  esac
  shift
done
[ "$file" = "$DOWN" ] && exit 1
if [ -n "$method" ]; then
  printf '%s' "$body" >"$DATA/posted"
  exit 0
fi
[ "$file" = standing ] && { file=comments; filter=".[0] | $filter"; }
[ "$file" = compare ] && [ "$filter" = . ] && exec cat "$DATA/pr.diff"
[ "$file" = contents ] && exec cat "$DATA/contents"
jq -r "$filter" "$DATA/$file"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export REPO=o/r PR=7 HEAD_SHA=abc1234def BASE_SHA=ba5e STATUS=no-result RESULT='' DOWN=''
  echo '[]' >"$DATA/comments"
  echo '[]' >"$DATA/reviews"
  echo '{"merge_base_commit": {"sha": "0123456789"}}' >"$DATA/compare"
  echo '{"merge_base_commit": {"sha": "9999999999"}}' >"$DATA/compare_old"
  echo '{"check_runs": [{"status": "completed"}]}' >"$DATA/checks"
  pr false '- [ ] Owner read the diff'
}

pr() { jq -n --argjson draft "$1" --arg body "$2" \
  '{draft: $draft, body: $body, base: {sha: "ba5e"}, head: {sha: "abc1234def"}}' >"$DATA/pr"; }

# hand_review COUNTS [COMMIT] [ASSOCIATION] [STATE] [ONTO]
hand_review() {
  local first="Hand review of $HEAD_SHA onto ${5:-0123456789} · Correctness: $1"
  jq --arg b "$first"$'\r\nReviewer: x' --arg c "${2:-$HEAD_SHA}" \
    --arg a "${3:-OWNER}" --arg s "${4:-COMMENTED}" \
    '. + [{commit_id: $c, state: $s, author_association: $a, user: {type: "User"}, body: $b}]' \
    "$DATA/reviews" >"$DATA/new"
  mv "$DATA/new" "$DATA/reviews"
}

# summary HEAD MUST_FIX [ONTO]
summary() {
  local second="Claude review of $1 onto ${3:-0123456789} · Correctness: 3 (must-fix: $2)"
  jq -n --arg b "<!-- claude-review -->"$'\n'"$second" \
    '[{id: 1, user: {login: "github-actions[bot]"}, body: $b}]' >"$DATA/comments"
}

step() { # step JOB NAME, as Actions runs it
  yq -r ".jobs.$1.steps[] | select(.name == \"$2\") | .run" \
    "$REPO_ROOT/.github/workflows/claude-review.yml" >"$BATS_TEST_TMPDIR/step.sh"
  [ -s "$BATS_TEST_TMPDIR/step.sh" ]
  run bash --noprofile --norc -eo pipefail "$BATS_TEST_TMPDIR/step.sh"
}
gate() { step gate 'Hold the merge until a review leaves no must-fix finding'; }
post() { step post 'Post or update the review comment'; }

@test "no review of a PR with the box holds the merge, whatever the reason" {
  for STATUS in no-result no-federation no-prompt no-diff ''; do
    gate
    [ "$status" -eq 1 ] || { echo "passed: '$STATUS'"; false; }
    [[ "$output" == *"Hand review of abc1234def onto 0123456789 · Correctness: "* ]]
  done
}

@test "every spelling of the box holds, ticked or not" {
  for box in '- [x] Owner read the diff' '- [X] Owner read the diff' '  * [ ] Owner read the diff'; do
    pr false "text"$'\r\n'"$box"$'\r\n'
    gate
    [ "$status" -eq 1 ] || { echo "passed: $box"; false; }
  done
}

@test "a PR without the box passes with no review; a draft with it does not" {
  pr false 'plain body'
  gate
  [ "$status" -eq 0 ]
  pr true '- [ ] Owner read the diff'
  gate
  [ "$status" -eq 1 ]
  [[ "$output" == *"while a draft"* ]]
}

@test "a Claude review decides by its must-fix findings" {
  STATUS=ok RESULT='{"correctness":[{"severity":"nit"}]}'
  gate
  [ "$status" -eq 0 ]
  RESULT='{"correctness":[{"severity":"nit"},{"severity":"must-fix"}]}'
  gate
  [ "$status" -eq 1 ]
}

@test "the summary comment counts for its own commit and base only" {
  summary abc1234def 0
  gate
  [ "$status" -eq 0 ]
  summary abc1234999 0
  gate
  [ "$status" -eq 1 ]
  summary abc1234def 0 9999999
  gate
  [ "$status" -eq 1 ]
}

@test "a hand review with no must-fix left opens the gate" {
  hand_review '2 (must-fix: 0)'
  gate
  [ "$status" -eq 0 ]
}

@test "the newest hand review counts" {
  hand_review '2 (must-fix: 0)'
  hand_review '2 (must-fix: 1)'
  gate
  [ "$status" -eq 1 ]
  [[ "$output" == *"1 must-fix"* ]]
}

@test "a hand review of another commit or base, by a stranger, or dismissed does not count" {
  hand_review '0 (must-fix: 0)' 999
  hand_review '0 (must-fix: 0)' "$HEAD_SHA" CONTRIBUTOR
  hand_review '0 (must-fix: 0)' "$HEAD_SHA" OWNER DISMISSED
  hand_review '0 (must-fix: 0)' "$HEAD_SHA" OWNER COMMENTED 9999999
  gate
  [ "$status" -eq 1 ]
}

@test "a hand review cannot clear a finding of the Claude review" {
  summary abc1234def 1
  hand_review '0 (must-fix: 0)'
  gate
  [ "$status" -eq 1 ]
}

@test "an API failure holds the merge instead of reading as no finding" {
  pr false 'plain body'
  for DOWN in comments reviews pr compare; do
    gate
    [ "$status" -ne 0 ] || { echo "passed: $DOWN"; false; }
  done
}

@test "while a review of the head runs, the gate waits without asking for a hand review" {
  echo '{"check_runs": [{"status": "completed"}, {"status": "in_progress"}]}' >"$DATA/checks"
  gate
  [ "$status" -eq 1 ]
  [[ "$output" == *"still running"* ]]
  [[ "$output" != *"by hand"* ]]
}

@test "a failed rerun keeps the review of the same diff, and replaces any other" {
  summary abc1234def 1
  EVENT=pull_request post
  [ "$status" -eq 0 ]
  [ ! -e "$DATA/posted" ]
  DOWN=standing EVENT=pull_request post
  [ "$status" -ne 0 ]
  [ ! -e "$DATA/posted" ]
  summary abc1234def 1 9999999
  EVENT=pull_request post
  [ "$status" -eq 0 ]
  grep -q '^No Claude review of abc1234 (no-result);' "$DATA/posted"
}

@test "the gate reads what the post job writes" {
  export STATUS=ok RESULT='{"correctness":[{"severity":"must-fix","file":"a","line":1,"how":"b"}],"looked_at":[]}'
  EVENT=pull_request post
  [ "$status" -eq 0 ]
  jq -n --rawfile b "$DATA/posted" '[{id: 1, user: {login: "github-actions[bot]"}, body: $b}]' >"$DATA/comments"
  STATUS=no-result RESULT=''
  gate
  [ "$status" -eq 1 ]
  [[ "$output" == *"1 must-fix"* ]]
}

@test "a diff over the limit is not reviewed in part" {
  export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out" EVENT=pull_request
  mkdir "$RUNNER_TEMP"
  printf '## 見方\nx\n## 1. 見るもの\nx\n' >"$DATA/contents"
  for bytes in 70000 70001; do
    : >"$GITHUB_OUTPUT"
    head -c "$bytes" /dev/zero | tr '\0' a >"$DATA/pr.diff"
    DEFAULT_BRANCH=main step review 'Build the prompt'
    [ "$status" -eq 0 ]
    if [ "$bytes" -eq 70000 ]; then [ -s "$GITHUB_OUTPUT" ]; else [ ! -s "$GITHUB_OUTPUT" ]; fi
  done
}

@test "a rerun that reviewed the diff onto an old base opens and posts nothing" {
  export STATUS=ok RESULT='{"correctness":[],"looked_at":[]}' BASE_SHA=01dba5e
  gate
  [ "$status" -eq 1 ]
  EVENT=pull_request post
  [ "$status" -eq 0 ]
  [ ! -e "$DATA/posted" ]
}
