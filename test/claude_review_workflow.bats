#!/usr/bin/env bats

# Tests for the claude-review-gate job of .github/workflows/claude-review.yml:
# a PR the owner reads must not turn green without a review of its head.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  GATE="$BATS_TEST_TMPDIR/gate.sh"
  yq -r '.jobs.gate.steps[0].run' "$REPO_ROOT/.github/workflows/claude-review.yml" >"$GATE"
  export DATA="$BATS_TEST_TMPDIR"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # Answers from files, through the real --jq filter; DOWN names the call that fails.
  cat >"$BATS_TEST_TMPDIR/bin/gh" <<'EOF'
#!/bin/bash
filter=.
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    repos/*/comments) file=comments ;;
    repos/*/reviews) file=reviews ;;
    repos/*/pulls/7) file=pr ;;
  esac
  shift
done
[ "$file" = "$DOWN" ] && exit 1
jq -r "$filter" "$DATA/$file"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export REPO=o/r PR=7 HEAD_SHA=abc1234def STATUS=no-result RESULT='' DOWN=''
  echo '[]' >"$DATA/comments"
  echo '[]' >"$DATA/reviews"
  pr false '- [ ] Owner read the diff'
}

pr() { jq -n --argjson draft "$1" --arg body "$2" '{draft: $draft, body: $body}' >"$DATA/pr"; }

# hand_review COUNTS [COMMIT] [ASSOCIATION] [STATE]
hand_review() {
  jq --arg b "Hand review of abc1234 · Correctness: $1"$'\r\nReviewer: x' --arg c "${2:-$HEAD_SHA}" \
    --arg a "${3:-OWNER}" --arg s "${4:-COMMENTED}" \
    '. + [{commit_id: $c, state: $s, author_association: $a, user: {type: "User"}, body: $b}]' \
    "$DATA/reviews" >"$DATA/new"
  mv "$DATA/new" "$DATA/reviews"
}

summary() {
  jq -n --arg b "<!-- claude-review -->"$'\n'"Claude review of $1 · Correctness: 3 (must-fix: $2)" \
    '[{user: {login: "github-actions[bot]"}, body: $b}]' >"$DATA/comments"
}

# As `shell: bash` runs it on Actions.
gate() { run bash --noprofile --norc -eo pipefail "$GATE"; }

@test "no review of a PR with the box holds the merge, whatever the reason" {
  for STATUS in no-result no-federation no-prompt no-diff ''; do
    gate
    [ "$status" -eq 1 ] || { echo "passed: '$STATUS'"; false; }
    [[ "$output" == *"No review of abc1234"* ]]
  done
}

@test "every spelling of the box holds, ticked or not" {
  for box in '- [x] Owner read the diff' '- [X] Owner read the diff' '  * [ ] Owner read the diff'; do
    pr false "text"$'\r\n'"$box"$'\r\n'
    gate
    [ "$status" -eq 1 ] || { echo "passed: $box"; false; }
  done
}

@test "a PR without the box, and a draft, pass with no review" {
  pr false 'plain body'
  gate
  [ "$status" -eq 0 ]
  pr true '- [ ] Owner read the diff'
  gate
  [ "$status" -eq 0 ]
}

@test "a Claude review decides by its must-fix findings" {
  STATUS=ok RESULT='{"correctness":[{"severity":"nit"}]}'
  gate
  [ "$status" -eq 0 ]
  RESULT='{"correctness":[{"severity":"nit"},{"severity":"must-fix"}]}'
  gate
  [ "$status" -eq 1 ]
}

@test "the summary comment counts for its own commit only" {
  summary abc1234 0
  gate
  [ "$status" -eq 0 ]
  summary 9999999 0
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

@test "a hand review of another commit, by a stranger, or dismissed does not count" {
  hand_review '0 (must-fix: 0)' 999
  hand_review '0 (must-fix: 0)' "$HEAD_SHA" CONTRIBUTOR
  hand_review '0 (must-fix: 0)' "$HEAD_SHA" OWNER DISMISSED
  gate
  [ "$status" -eq 1 ]
}

@test "a hand review cannot clear a finding of the Claude review" {
  summary abc1234 1
  hand_review '0 (must-fix: 0)'
  gate
  [ "$status" -eq 1 ]
}

@test "an API failure holds the merge instead of reading as no finding" {
  pr false 'plain body'
  for DOWN in comments reviews pr; do
    gate
    [ "$status" -ne 0 ] || { echo "passed: $DOWN"; false; }
  done
}
