#!/usr/bin/env bats

# Tests for bin/worktree_new.sh, which cuts a linked worktree off the *remote*
# default branch so a second, parallel line of work can start without touching
# the primary checkout.
#
# The fixture is a clone of a bare "origin", because the whole point of the
# script is where it branches from: every case that matters is about the base
# commit being origin/main rather than whatever HEAD happens to be.
#
# stdout carries the path and nothing else — the zsh `W` helper cd's into
# "$(worktree_new.sh ...)", so a stray progress line would become a directory
# name. Several cases assert that split explicitly.

# `run --separate-stderr` is a 1.5.0 flag; without this it only warns and the
# two streams stay merged, which is exactly what those cases are testing apart.
bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SCRIPT="$REPO_ROOT/bin/worktree_new.sh"
  TMP="$(fixture_tmpdir)"

  ORIGIN="$TMP/origin.git"
  git init -q --bare -b main "$ORIGIN"

  SEED="$TMP/seed"
  git init -q -b main "$SEED"
  git -C "$SEED" config user.email t@t.test
  git -C "$SEED" config user.name test
  git -C "$SEED" commit -q --allow-empty -m "feat: init"
  git -C "$SEED" remote add origin "$ORIGIN"
  git -C "$SEED" -c push.negotiate=false push -q origin main

  REPO="$TMP/repo"
  git clone -q "$ORIGIN" "$REPO"
  git -C "$REPO" config user.email t@t.test
  git -C "$REPO" config user.name test

  export DOTFILES_WORKTREE_ROOT="$TMP/worktrees"
}

teardown() {
  rm -rf "$TMP"
}

# --- argument handling -----------------------------------------------------

@test "usage: no branch name is a usage error, not a guess" {
  cd "$REPO"
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

@test "usage: rejects a branch without a Conventional-Commits type prefix" {
  cd "$REPO"
  run "$SCRIPT" my-branch
  [ "$status" -eq 1 ]
  [[ "$output" == *"<type>/<short-desc>"* ]]
}

@test "usage: rejects an unknown type prefix" {
  cd "$REPO"
  run "$SCRIPT" wip/thing
  [ "$status" -eq 1 ]
}

@test "usage: accepts every documented type" {
  cd "$REPO"
  for type in feat fix chore docs refactor ci test revert; do
    run "$SCRIPT" "$type/thing-$type"
    [ "$status" -eq 0 ]
  done
}

@test "refuses to run outside a git repository" {
  cd "$TMP"
  run "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  # Named, not just non-zero: a missing script also exits non-zero, and that
  # would leave this case passing forever without the script existing.
  [[ "$output" == *"not a git repository"* ]]
}

@test "refuses when origin names no default branch, and prints no path" {
  # Stopping here, before any directory is made, is what is guarded: exit 0
  # with an empty stdout would send `cd "$(worktree_new.sh ...)"` somewhere
  # unintended, and carrying on would leave half-made directories behind.
  # The origin has only `trunk`: no origin/HEAD, no main, no master.
  local lone="$TMP/lone"
  git init -q -b trunk "$lone"
  git -C "$lone" -c user.email=t@t.test -c user.name=test commit -q --allow-empty -m "feat: init"
  git init -q --bare -b trunk "$TMP/trunk.git"
  git -C "$lone" remote add origin "$TMP/trunk.git"
  git -C "$lone" -c push.negotiate=false push -q origin trunk
  git -C "$lone" fetch -q origin
  # git 2.48+ fetch records origin/HEAD by itself; drop it so none is named.
  git -C "$lone" remote set-head origin --delete

  cd "$lone"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cannot tell which branch origin defaults to"* ]]
  [ ! -e "$DOTFILES_WORKTREE_ROOT/lone" ]
}

# --- what it creates -------------------------------------------------------

@test "creates the worktree under the root, one directory per repo" {
  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  [ -d "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" ]
  [ -e "$DOTFILES_WORKTREE_ROOT/repo/feat-thing/.git" ]
}

@test "prints the path on stdout and nothing else" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  [ "$output" = "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" ]
}

@test "the new worktree is on the requested branch" {
  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  run git -C "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" branch --show-current
  [ "$output" = "feat/thing" ]
}

@test "branches off origin's default branch, not the current HEAD" {
  # Put a commit on the local checkout that origin has never seen. A worktree
  # cut from HEAD would carry it; one cut from origin/main must not.
  git -C "$REPO" switch -q -c chore/local-detour
  git -C "$REPO" commit -q --allow-empty -m "chore: local only"
  local stray
  stray=$(git -C "$REPO" rev-parse HEAD)

  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]

  run git -C "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" rev-parse HEAD
  [ "$output" != "$stray" ]
  [ "$output" = "$(git -C "$REPO" rev-parse origin/main)" ]
}

@test "picks up commits pushed to origin after the clone" {
  git -C "$SEED" commit -q --allow-empty -m "feat: newer"
  git -C "$SEED" -c push.negotiate=false push -q origin main
  local newest
  newest=$(git -C "$SEED" rev-parse HEAD)

  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]

  run git -C "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" rev-parse HEAD
  [ "$output" = "$newest" ]
}

@test "leaves the primary checkout on the branch it was on" {
  git -C "$REPO" switch -q -c chore/staying-put
  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  run git -C "$REPO" branch --show-current
  [ "$output" = "chore/staying-put" ]
}

# --- running it twice ------------------------------------------------------

@test "a second run returns the same path instead of failing" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local first="$output"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
}

@test "a second run does not reset work already done in the worktree" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"
  git -C "$wt" commit -q --allow-empty -m "feat: work in progress"
  local wip
  wip=$(git -C "$wt" rev-parse HEAD)

  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  run git -C "$wt" rev-parse HEAD
  [ "$output" = "$wip" ]
}

@test "a second run leaves uncommitted changes untouched" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"

  printf 'base\n' >"$wt/tracked.txt"
  git -C "$wt" add tracked.txt
  git -C "$wt" commit -q -m "feat: add tracked file"
  printf 'edited\n' >"$wt/tracked.txt"
  printf 'staged\n' >"$wt/staged.txt"
  git -C "$wt" add staged.txt
  printf 'untracked\n' >"$wt/untracked.txt"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  [ "$output" = "$wt" ]
  [ "$(cat "$wt/tracked.txt")" = "edited" ]
  [ "$(cat "$wt/staged.txt")" = "staged" ]
  [ "$(cat "$wt/untracked.txt")" = "untracked" ]
  run git -C "$wt" diff --cached --name-only
  [ "$output" = "staged.txt" ]
}

@test "refuses a moved worktree when only the registration is left" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"

  mv "$wt" "$TMP/moved"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
  [ ! -e "$wt" ]
  [ -d "$TMP/moved" ]
  run git -C "$REPO" worktree list --porcelain
  [[ "$output" == *"branch refs/heads/feat/thing"* ]]
}

@test "refuses another git repo sitting at the registered path" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"

  rm -rf "$wt"
  git init -q -b feat/thing "$wt"
  git -C "$wt" config user.email t@t.test
  git -C "$wt" config user.name test
  printf 'other repo\n' >"$wt/other.txt"
  git -C "$wt" add other.txt
  git -C "$wt" commit -q -m "feat: separate repo"
  local other_head
  other_head=$(git -C "$wt" rev-parse HEAD)

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
  [ "$(cat "$wt/other.txt")" = "other repo" ]
  [ "$(git -C "$wt" rev-parse HEAD)" = "$other_head" ]
}

@test "refuses another worktree of the same repo on a different branch at that path" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"

  run --separate-stderr "$SCRIPT" feat/other
  [ "$status" -eq 0 ]
  local other="$output"

  rm -rf "$wt"
  mv "$other" "$wt"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
  run git -C "$wt" branch --show-current
  [ "$output" = "feat/other" ]
}

@test "refuses a non-git directory sitting at the registered path" {
  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local wt="$output"

  rm -rf "$wt"
  mkdir -p "$wt"
  printf 'keep\n' >"$wt/note.txt"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
  [ "$(cat "$wt/note.txt")" = "keep" ]
}

@test "reuses a worktree when the worktree root is a symlink" {
  local real_root="$TMP/real-worktrees"
  local link_root="$TMP/link-worktrees"
  mkdir -p "$real_root"
  ln -s "$real_root" "$link_root"
  export DOTFILES_WORKTREE_ROOT="$link_root"

  cd "$REPO"
  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  local first="$output"
  [ "$first" = "$link_root/repo/feat-thing" ]
  [ -d "$real_root/repo/feat-thing" ]

  printf 'wip\n' >"$first/wip.txt"

  run --separate-stderr "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
  [ "$(cat "$first/wip.txt")" = "wip" ]
}

@test "refuses a branch already checked out in the primary checkout" {
  git -C "$REPO" switch -q -c feat/thing
  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"already checked out"* ]]
}

# --- reusing an existing branch --------------------------------------------

@test "reuses an existing local branch rather than moving it" {
  git -C "$REPO" branch feat/thing origin/main
  git -C "$REPO" switch -q feat/thing
  git -C "$REPO" commit -q --allow-empty -m "feat: earlier work"
  local earlier
  earlier=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" switch -q main

  cd "$REPO"
  run "$SCRIPT" feat/thing
  [ "$status" -eq 0 ]
  run git -C "$DOTFILES_WORKTREE_ROOT/repo/feat-thing" rev-parse HEAD
  [ "$output" = "$earlier" ]
}
