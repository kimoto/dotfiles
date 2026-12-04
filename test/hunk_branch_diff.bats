#!/usr/bin/env bats

# Tests for bin/hunk_branch_diff.sh (prefix + V): which commit hunk is told to
# diff against. A wrong base still opens a pane full of plausible changes, so
# only a test notices: main's newer commits would show up reversed, as if this
# branch had undone them.
#
# A stub `hunk` on PATH prints the arguments it was given instead of opening a
# TUI.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SCRIPT="$REPO_ROOT/bin/hunk_branch_diff.sh"
  TMP="$(fixture_tmpdir)"

  mkdir "$TMP/bin"
  printf '#!/bin/sh\necho "hunk $*"\n' >"$TMP/bin/hunk"
  chmod +x "$TMP/bin/hunk"
  PATH="$TMP/bin:$PATH"

  ORIGIN="$TMP/origin.git"
  git init -q --bare -b main "$ORIGIN"
  REPO="$TMP/repo"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.email t@t.test
  git -C "$REPO" config user.name test
  git -C "$REPO" commit -q --allow-empty -m "feat: init"
}

teardown() {
  cd /
  rm -rf "$TMP"
}

# The branch leaves main at FORK; main then moves on past it.
branch_off_moving_main() {
  git -C "$REPO" remote add origin "$ORIGIN"
  git -C "$REPO" -c push.negotiate=false push -q origin main
  FORK=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" switch -q -c feat/topic
  git -C "$REPO" commit -q --allow-empty -m "feat: on the branch"
  git -C "$REPO" switch -q main
  git -C "$REPO" commit -q --allow-empty -m "feat: main moves on"
  git -C "$REPO" -c push.negotiate=false push -q origin main
  MAIN_TIP=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" switch -q feat/topic
}

@test "diffs from where the branch left origin/HEAD, not from main's tip" {
  branch_off_moving_main
  git -C "$REPO" remote set-head origin main
  cd "$REPO"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "hunk diff --watch $FORK" ]
  [ "$FORK" != "$MAIN_TIP" ]
}

@test "a default branch other than main wins over origin/main" {
  branch_off_moving_main
  # trunk holds the branch's own commit, so its merge-base is not main's.
  git -C "$REPO" -c push.negotiate=false push -q origin feat/topic~0:refs/heads/trunk
  TRUNK_BASE=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" fetch -q origin
  git -C "$REPO" remote set-head origin trunk
  git -C "$REPO" commit -q --allow-empty -m "feat: more on the branch"
  cd "$REPO"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "hunk diff --watch $TRUNK_BASE" ]
  [ "$TRUNK_BASE" != "$FORK" ]
}

@test "falls back to origin/main when origin/HEAD is not set" {
  branch_off_moving_main
  git -C "$REPO" remote set-head origin -d 2>/dev/null || true
  cd "$REPO"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "hunk diff --watch $FORK" ]
}

@test "with no remote it shows HEAD, the plain prefix + v view" {
  cd "$REPO"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "hunk diff --watch HEAD" ]
}
