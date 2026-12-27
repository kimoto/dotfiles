#!/usr/bin/env bats

# Behavioural tests for bin/dotfiles_sync_check.sh, the shell-startup reminder
# that nags when the dotfiles repo is out of sync between machines.
#
# The script only prints the cached result of the *previous* run and recomputes
# the state in a detached background job (same design as brew_bundle_check.sh),
# so most tests assert in two steps: run once, wait_for the background refresh,
# then run again to observe the nag.
#
# The script always inspects its OWN repo (dirname "$0"/..), so each test runs
# a *copy* of the script placed inside a throwaway git repo. That repo is wired
# to a local bare "remote" to exercise the ahead/behind branches without any
# network. XDG_CACHE_HOME is redirected into the temp dir and a fresh fetch
# stamp is pre-written so the script's once-per-24h background `git fetch`
# never fires (no network, no flakiness). Warnings go to stderr, which bats
# folds into $output.

setup() {
  # The opt-out a caller's shell may export would short-circuit every test
  # below into silence; the test that wants it sets it itself.
  unset DOTFILES_NO_SYNC_CHECK
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SRC="$REPO_ROOT/bin/dotfiles_sync_check.sh"
  TMP="$(mktemp -d)"
  export XDG_CACHE_HOME="$TMP/cache"
  CACHE="$XDG_CACHE_HOME/dotfiles"

  REPO="$TMP/repo"
  mkdir -p "$REPO/bin"
  cp "$SRC" "$REPO/bin/dotfiles_sync_check.sh"
  SCRIPT="$REPO/bin/dotfiles_sync_check.sh"

  git -c init.defaultBranch=main init -q "$REPO"
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name "Test"
  echo seed >"$REPO/seed.txt"
  git -C "$REPO" add -A          # includes the copied bin/ script, so a fresh repo is clean
  git -C "$REPO" commit -qm "feat: seed"

  # Pre-stamp the fetch cache as "just fetched" so the script skips its
  # background git fetch entirely.
  mkdir -p "$XDG_CACHE_HOME/dotfiles"
  date +%s >"$XDG_CACHE_HOME/dotfiles/last_fetch"
}

teardown() {
  # A detached background refresh may still be recreating git lock files under
  # $TMP while we delete it; retry until the tree stays gone.
  for _ in $(seq 1 20); do
    rm -rf "$TMP" 2>/dev/null
    [ ! -e "$TMP" ] && return 0
    sleep 0.1
  done
  rm -rf "$TMP"
}

# Give $REPO a bare upstream and push main so @{upstream} is tracked.
add_upstream() {
  git init -q --bare "$TMP/remote.git"
  git -C "$REPO" remote add origin "$TMP/remote.git"
  git -C "$REPO" push -q -u origin main
}

# Poll until the condition holds (~5s timeout) — the detached background
# refresh leaves no process handle to wait on.
wait_for() {
  for _ in $(seq 1 50); do
    eval "$1" && return 0
    sleep 0.1
  done
  echo "timed out waiting for: $1" >&2
  return 1
}

@test "DOTFILES_NO_SYNC_CHECK short-circuits with no output" {
  echo dirty >>"$REPO/seed.txt"          # would otherwise warn
  DOTFILES_NO_SYNC_CHECK=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # And no background job was spawned either. One would be forked before the
  # script returned, so it is either still running or has written its result.
  # Not `! pgrep`: bash does not stop on a negated command that is not the last.
  if pgrep -f -- "$SCRIPT" >/dev/null; then echo "a background job is running" >&2; false; fi
  [ ! -f "$CACHE/sync_status" ]
}

@test "first run is silent and populates the cache in the background" {
  echo dirty >>"$REPO/seed.txt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  wait_for '[ -s "$CACHE/sync_status" ]'
}

@test "clean repo with no upstream stays silent across runs" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # The result cache exists but is empty.
  wait_for '[ -f "$CACHE/sync_status" ]'
  [ ! -s "$CACHE/sync_status" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "warns about uncommitted changes" {
  echo dirty >>"$REPO/seed.txt"
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"uncommitted changes"* ]]
}

@test "warns about untracked files too" {
  echo new >"$REPO/untracked.txt"
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  run "$SCRIPT"
  [[ "$output" == *"uncommitted changes"* ]]
}

@test "warns about unpushed commits when ahead of upstream" {
  add_upstream
  echo more >>"$REPO/seed.txt"
  git -C "$REPO" commit -qam "feat: ahead"
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"unpushed commit"* ]]
  [[ "$output" != *"behind upstream"* ]]
}

# Push a commit to branch $1 from a second clone, then refresh our
# remote-tracking ref (the script itself won't fetch — stamp is fresh), leaving
# HEAD behind.
advance_upstream() {
  local branch="${1:-main}"
  [ -d "$TMP/other" ] || git clone -q "$TMP/remote.git" "$TMP/other"
  git -C "$TMP/other" config user.email other@example.com
  git -C "$TMP/other" config user.name "Other"
  git -C "$TMP/other" fetch -q origin
  git -C "$TMP/other" checkout -q -B "$branch" "origin/$branch"
  echo upstream >>"$TMP/other/seed.txt"
  git -C "$TMP/other" commit -qam "feat: upstream change"
  git -C "$TMP/other" push -q origin "$branch"
  git -C "$REPO" fetch -q origin
}

@test "fast-forwards a clean main that is behind, and says so" {
  add_upstream
  advance_upstream
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse origin/main)" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pulled 1 commit"* ]]
  [[ "$output" != *"behind upstream"* ]]
}

@test "a failed git status blocks the fast-forward until the check recovers" {
  add_upstream
  advance_upstream
  before=$(git -C "$REPO" rev-parse HEAD)
  warning="could not read git status"
  git -C "$REPO" config status.showUntrackedFiles invalid
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  wait_for '[ -f "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
  grep -qF "$warning" "$CACHE/sync_status"

  git -C "$REPO" config --unset status.showUntrackedFiles
  run "$SCRIPT"
  [[ "$output" == *"$warning"* ]]
  wait_for 'grep -q "pulled 1 commit" "$CACHE/sync_status"'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse origin/main)" ]
  run "$SCRIPT"
  [[ "$output" == *"pulled 1 commit"* ]]
  [[ "$output" != *"$warning"* ]]
}

@test "a dirty tree is not fast-forwarded, only warned about" {
  add_upstream
  advance_upstream
  echo new >"$REPO/untracked.txt"
  before=$(git -C "$REPO" rev-parse HEAD)
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
  run "$SCRIPT"
  [[ "$output" == *"behind upstream"* ]]
  [[ "$output" != *"pulled"* ]]
}

@test "a branch other than main is not fast-forwarded" {
  add_upstream
  git -C "$REPO" switch -qc topic
  git -C "$REPO" push -q -u origin topic
  advance_upstream topic
  before=$(git -C "$REPO" rev-parse HEAD)
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
  run "$SCRIPT"
  [[ "$output" == *"behind upstream"* ]]
}

@test "a machine following stable is fast-forwarded along stable" {
  add_upstream
  git -C "$REPO" push -q origin main:stable
  git -C "$REPO" switch -q -c stable --track origin/stable
  advance_upstream main
  git -C "$REPO" push -q origin origin/main:refs/heads/stable
  git -C "$REPO" fetch -q origin
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse origin/stable)" ]
  run "$SCRIPT"
  [[ "$output" == *"pulled 1 commit"* ]]
}

@test "a stable that main does not contain is not pulled, and is named" {
  add_upstream
  git -C "$REPO" push -q origin main:stable
  git -C "$REPO" switch -q -c stable --track origin/stable
  before=$(git -C "$REPO" rev-parse HEAD)
  advance_upstream stable
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
  run "$SCRIPT"
  [[ "$output" == *"origin/stable is not on main"* ]]
  [[ "$output" != *"git pull"* ]]
}

@test "a commit made on stable is pointed at a branch, not at push" {
  add_upstream
  git -C "$REPO" push -q origin main:stable
  git -C "$REPO" switch -q -c stable --track origin/stable
  echo mine >"$REPO/mine.txt"
  git -C "$REPO" add mine.txt
  git -C "$REPO" commit -qm "feat: local"
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  run "$SCRIPT"
  [[ "$output" == *"commit(s) on stable"* ]]
  [[ "$output" != *"push"* ]]
}

@test "a branch tracking another branch's upstream is not fast-forwarded" {
  add_upstream
  git -C "$REPO" push -q origin main:stable
  git -C "$REPO" switch -q -c stable --track origin/main
  advance_upstream main
  before=$(git -C "$REPO" rev-parse HEAD)
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
}

@test "main with unpushed commits is not merged into" {
  add_upstream
  advance_upstream
  echo mine >"$REPO/mine.txt"
  git -C "$REPO" add mine.txt
  git -C "$REPO" commit -qm "feat: local"
  before=$(git -C "$REPO" rev-parse HEAD)
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  [ "$(git -C "$REPO" rev-parse HEAD)" = "$before" ]
  run "$SCRIPT"
  [[ "$output" == *"behind upstream"* ]]
  [[ "$output" == *"unpushed commit"* ]]
}

@test "stale warning clears one run after the repo becomes clean" {
  echo dirty >>"$REPO/seed.txt"
  run "$SCRIPT"
  wait_for '[ -s "$CACHE/sync_status" ]'
  # Repo becomes clean; this run still shows the (stale) cached warning.
  git -C "$REPO" checkout -q -- seed.txt
  run "$SCRIPT"
  [[ "$output" == *"uncommitted changes"* ]]
  wait_for '[ ! -s "$CACHE/sync_status" ]'
  run "$SCRIPT"
  [ -z "$output" ]
}

@test "startup does not block on a slow git" {
  # Stub git: any invocation sleeps 3s. The foreground must return before even
  # a single git call could have finished.
  STUB="$TMP/stubbin"
  mkdir -p "$STUB"
  printf '#!/bin/bash\nsleep 3\nexit 0\n' >"$STUB/git"
  chmod +x "$STUB/git"

  start=$(date +%s)
  PATH="$STUB:$PATH" "$SCRIPT" >/dev/null 2>&1
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -lt 3 ]
}

@test "foreground spawns no helper processes (all forks are in the background job)" {
  # Every process an interactive shell starts before it can draw a prompt is
  # paid at startup, so resolving the repo root and creating the cache dir must
  # happen inside the detached job, not in the foreground. Stub the helpers this
  # script uses to sleep 3s each: if any of them is still on the foreground
  # path, the run cannot return in under 3 seconds.
  STUB="$TMP/stubbin"
  mkdir -p "$STUB"
  for c in readlink dirname mkdir; do
    printf '#!/bin/bash\nsleep 3\nexit 0\n' >"$STUB/$c"
    chmod +x "$STUB/$c"
  done

  start=$(date +%s)
  PATH="$STUB:$PATH" "$SCRIPT" >/dev/null 2>&1
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -lt 3 ]
}
