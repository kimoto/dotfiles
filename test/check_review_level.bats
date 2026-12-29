#!/usr/bin/env bats

# Tests for bin/check_review_level.sh: a PR touching agent permissions, hooks
# or workflows passes only when its body is review: required with the box.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/bin/check_review_level.sh"
  BODY="$BATS_TEST_TMPDIR/body.md"
}

required_body() {
  cat >"$BODY" <<'EOF'
What changes for you: x · [review: required](https://example/#review-levels) · safety · loosens

- [ ] Owner read the diff
EOF
}

optional_body() {
  echo 'What changes for you: x · [review: optional](https://example/#review-levels) · plumbing' >"$BODY"
}

@test "an ordinary change passes at any level" {
  optional_body
  run "$SCRIPT" "$BODY" <<<$'README.md\nconfig/nvim/init.lua'
  [ "$status" -eq 0 ]
}

@test "each sensitive path holds an optional PR" {
  optional_body
  for f in .github/workflows/ci.yml .claude/settings.json .claude/hooks/worktree-guard.sh \
    claudecode/settings-cloud.json claudecode/agents/review-tests.md codex/config.toml \
    bin/claude_review_gate.sh bin/install_claude_review_gate.sh lefthook.yml .gitconfig.agent \
    bin/check_review_level.sh bin/rule_change_ask.sh bin/refresh_cloud_session.sh \
    bin/setup_cloud_session.sh bin/link_claude_dir.sh bin/web_reader.sh \
    claudecode/skills/web-reader/prompt.md; do
    run "$SCRIPT" "$BODY" <<<"$f"
    [ "$status" -eq 1 ] || { echo "not held: $f"; false; }
    [[ "$output" == *"    $f"* ]]
  done
}

@test "a script an agent hook runs or sources is held like the hook" {
  # A hook that hands its verdict to another script (the secret scan to the gitleaks hook, the
  # privacy check to its commit-time verdict) is only as strict as that script.
  optional_body
  # Every call form the hooks use: "$HERE/x.sh", "${HERE}/x.sh", "${0%/*}/x.sh",
  # "$HOME/bin/x.sh", and the name handed to git_config_hook_runs.
  # A callee in a subdirectory ("$HERE/lib/x.sh") keeps its directory: bin/lib/x.sh, not bin/x.sh.
  callees=$( {
    grep -hoE '"\$(\{?HERE\}?|\{0%/\*\})/[A-Za-z0-9_/-]+\.sh"' "$REPO_ROOT"/bin/claude_*.sh |
      sed -E 's#^"\$(\{?HERE\}?|\{0%/\*\})/##; s#"$##; s#^#bin/#'
    grep -hoE '"\$HOME/bin/[A-Za-z0-9_/-]+\.sh"' "$REPO_ROOT"/bin/claude_*.sh |
      sed -E 's#^"\$HOME/##; s#"$##'
    grep -hoE 'git_config_hook_runs [^ ]+ [A-Za-z0-9_-]+\.sh' "$REPO_ROOT"/bin/claude_*.sh |
      sed -E 's#^.* ([A-Za-z0-9_-]+\.sh)$#bin/\1#'
  } | sort -u)
  # Both hand-offs must be found, so a call form the grep misses fails here instead of passing.
  [[ "$callees" == *bin/git_hook_gitleaks.sh* ]]
  [[ "$callees" == *bin/git_hook_claude_privacy.sh* ]]
  for f in $callees; do
    run "$SCRIPT" "$BODY" <<<"$f"
    [ "$status" -eq 1 ] || { echo "not held: $f"; false; }
  done
}

@test "lists only the sensitive paths" {
  optional_body
  run "$SCRIPT" "$BODY" <<<$'README.md\nlefthook.yml'
  [ "$status" -eq 1 ]
  [[ "$output" != *README.md* ]]
}

@test "a same-named file below the root is not sensitive" {
  optional_body
  run "$SCRIPT" "$BODY" <<<$'test/fixtures/lefthook.yml\ndocs/.github/workflows/x.yml'
  [ "$status" -eq 0 ]
}

@test "review: required with the box passes, ticked or not" {
  required_body
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 0 ]
  sed -i 's/\[ \]/[x]/' "$BODY"
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 0 ]
}

@test "review: required without the box is held" {
  required_body
  sed -i '/Owner read the diff/d' "$BODY"
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 1 ]
}

@test "the box without review: required is held" {
  optional_body
  echo '- [ ] Owner read the diff' >>"$BODY"
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 1 ]
}

@test "review: required counts only on the first-line field" {
  optional_body
  printf '%s\n' 'This is not [review: required](x) yet.' '- [ ] Owner read the diff' >>"$BODY"
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 1 ]
}

@test "a truncated file list is held" {
  optional_body
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ (more than 3000 files changed; the list is incomplete)'
  [ "$status" -eq 1 ]
}

@test "a later field line does not override the first" {
  optional_body
  printf '%s\n' 'What changes for you: y · [review: required](x)' '- [ ] Owner read the diff' >>"$BODY"
  run "$SCRIPT" "$BODY" <<<'.github/workflows/ci.yml'
  [ "$status" -eq 1 ]
}

@test "an owner box ticked when the PR opened does not count as the owner's" {
  required_body
  run "$SCRIPT" "$BODY" "" <<<lefthook.yml
  [ "$status" -eq 0 ]
  sed -i.bak 's/\[ \]/[x]/' "$BODY"
  for never in "" null; do
    run "$SCRIPT" "$BODY" "$never" <<<lefthook.yml
    [ "$status" -eq 1 ]
    [[ "$output" == *"ticked when the PR opened"* ]]
  done
  run "$SCRIPT" "$BODY" 2026-01-01T00:00:00Z <<<lefthook.yml
  [ "$status" -eq 0 ]
  run "$SCRIPT" "$BODY" "" <<<README.md
  [ "$status" -eq 0 ]
}
