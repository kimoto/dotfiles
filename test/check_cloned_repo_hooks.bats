#!/usr/bin/env bats

# Tests for bin/check_cloned_repo_hooks.sh: a hook planted in a repo someone
# handed over must never read as a clean clone.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  REPO="$BATS_TEST_TMPDIR/repo"
  git init -q "$REPO"
  mkdir -p "$REPO/.git/hooks"
  : >"$REPO/.git/hooks/pre-commit.sample"
}

@test "a planted hook fails the check and is named; samples alone pass" {
  run "$REPO_ROOT/bin/check_cloned_repo_hooks.sh" "$REPO"
  [ "$status" -eq 0 ]
  : >"$REPO/.git/hooks/post-checkout"
  run "$REPO_ROOT/bin/check_cloned_repo_hooks.sh" "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$REPO/.git/hooks/post-checkout"* ]] || return 1
  [[ "$output" != *"pre-commit.sample"* ]]
}

@test "a hook that is a link, or sits in a linked hooks directory, fails too" {
  # Its target may only appear with the branch checked out next.
  ln -s ../../planted "$REPO/.git/hooks/post-checkout"
  run "$REPO_ROOT/bin/check_cloned_repo_hooks.sh" "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"/post-checkout"* ]] || return 1

  rm "$REPO/.git/hooks/post-checkout"
  mv "$REPO/.git/hooks" "$REPO/elsewhere"
  : >"$REPO/elsewhere/post-merge"
  ln -s ../elsewhere "$REPO/.git/hooks"
  run "$REPO_ROOT/bin/check_cloned_repo_hooks.sh" "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"/post-merge"* ]]
}
