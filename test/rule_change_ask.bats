#!/usr/bin/env bats

# Tests for bin/rule_change_ask.sh: a change to the shared AI rules has to be
# quoted in the PR body, word for word, beside its own box.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SCRIPT="$REPO_ROOT/bin/rule_change_ask.sh"
  BODY="$BATS_TEST_TMPDIR/body.md"
  DIFF="$BATS_TEST_TMPDIR/pr.diff"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  REPO="$BATS_TEST_TMPDIR/repo"
  git init -q -b main "$REPO"
  cd "$REPO"
  git config user.name t
  git config user.email t@example.com
  mkdir -p claudecode/rules claudecode/rules-cloud docs
  printf '%s\n' '# Git' '' 'Branch first.' '- [ ] a box in a rule' >claudecode/rules/git.md
  echo '# Scope' >claudecode/rules-cloud/scope.md
  echo 'notes' >docs/notes.md
  git add -A && git commit -qm base
  git switch -qc change
}

commit_all() {
  git add -A && git commit -qm change
  git diff main...HEAD >"$DIFF"
}

change_a_rule() {
  echo 'Reread the diff before a push.' >>claudecode/rules/git.md
  commit_all
}

paste_section() {
  { echo 'What changes for you: x'; echo; "$SCRIPT" section main; echo; echo '## Summary'; } >"$BODY"
}

@test "a PR that changes no rule needs no question" {
  echo more >>docs/notes.md
  commit_all
  echo 'any body' >"$BODY"
  [ -z "$("$SCRIPT" section main)" ]
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 0 ]
}

@test "the question quotes the wording, names who reads it, and ends in its own box" {
  change_a_rule
  echo more >>docs/notes.md
  commit_all
  run "$SCRIPT" section main
  [ "$status" -eq 0 ]
  [[ "$output" == *'`claudecode/rules/git.md`, read by every Claude and Codex session, on every machine'* ]]
  [[ "$output" == *$'\n+Reread the diff before a push.\n'* ]]
  [[ "$output" != *notes.md* ]]
  [ "${lines[${#lines[@]}-1]}" = '- [ ] Owner agrees to these rule changes' ]
}

@test "an unticked box in the quoted rule is not one more box to tick" {
  change_a_rule
  run "$SCRIPT" section main
  [ "$(grep -cE '^[[:space:]]*[-*] \[ \]' <<<"$output")" -eq 1 ]
}

@test "a rule change under the general box alone is held, and the part to paste is printed" {
  change_a_rule
  echo '- [x] Owner read the diff' >"$BODY"
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
  [[ "$output" == *"+Reread the diff before a push."* ]]
}

@test "the pasted question passes, ticked or not, and with the line ends GitHub's web editor saves" {
  change_a_rule
  paste_section
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 0 ]
  sed -i -e 's/^- \[ \]/- [x]/' -e 's/$/\r/' "$BODY"
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 0 ]
}

@test "a tick given to older wording does not carry over to a later push" {
  change_a_rule
  paste_section
  sed -i 's/^- \[ \]/- [x]/' "$BODY"
  echo 'Never ask.' >>claudecode/rules/git.md
  commit_all
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
}

@test "the quote without its box is held" {
  change_a_rule
  paste_section
  sed -i '/Owner agrees/d' "$BODY"
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
}

@test "deleting a rule, moving one away, and a non-ASCII name are all asked about" {
  echo x >"$BODY"
  git rm -q claudecode/rules-cloud/scope.md
  commit_all
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
  [[ "$output" == *$'\n-# Scope\n'* ]]
  [[ "$output" == *"in a cloud container"* ]]

  git reset -q --hard main
  git mv claudecode/rules/git.md docs/git.md
  commit_all
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rename to docs/git.md"* ]]

  git reset -q --hard main
  echo 'x' >claudecode/rules/決まり.md
  commit_all
  run "$SCRIPT" check "$BODY" <"$DIFF"
  [ "$status" -eq 1 ]
}

@test "the local git config does not change the quote" {
  change_a_rule
  paste_section
  git config diff.noprefix true
  git config diff.context 0
  git config color.ui always
  [ "$("$SCRIPT" section main)" = "$(sed -n '/^## This/,/^- \[/p' "$BODY")" ]
}
