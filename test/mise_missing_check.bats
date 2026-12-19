#!/usr/bin/env bats

# mise is stubbed, or the answer would depend on what this machine has
# installed. The script prints the previous run's cache, so a case that wants
# the warning runs twice.

setup() {
  # The opt-out a caller's shell may export would short-circuit every test
  # below into silence; the test that wants it sets it itself.
  unset DOTFILES_NO_MISE_CHECK
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SCRIPT="$REPO_ROOT/bin/mise_missing_check.sh"
  TMP="$(mktemp -d)"
  export XDG_CACHE_HOME="$TMP/cache"
  CACHE="$XDG_CACHE_HOME/dotfiles"
  STUB_DIR="$TMP/bin"
  mkdir -p "$STUB_DIR"
  PATH="$STUB_DIR:$PATH"
  PIN=$(sed -n 's/^MISE_VERSION=.*:-\([^}]*\)}.*/\1/p' \
    "$REPO_ROOT/bin/install_check_tools.sh")
  [ -n "$PIN" ]
}

# Each run leaves a detached job that writes into the cache after the test
# has returned. Removing $TMP under it fails with "Directory not empty", and
# two jobs left running can finish in either order. The job is a fork of the
# script, so its command line still names the script while it runs. Waiting
# for a temp file instead missed a job that had not yet made one.
wait_for_jobs() {
  for _ in $(seq 1 50); do
    pgrep -f -- "$SCRIPT" >/dev/null || return 0
    sleep 0.1
  done
  echo "timed out waiting for the background runs of $SCRIPT" >&2
  return 1
}

teardown() {
  wait_for_jobs || true
  rm -rf "$TMP"
}

# $1 is what `--missing` prints, $2 what `--version` names (CI's pin if unset).
# Bare `ls` answers with an installed tool, so dropping the flag is caught here
# and not on a machine that then always warns.
#
# Each call gets its own directory prepended to PATH rather than rewriting
# $STUB_DIR/mise in place: the script under test backgrounds and detaches a
# `mise` invocation, so an earlier generation can still be mid-exec when the
# next stub_mise runs, and truncating a file that is currently being exec'd
# is a real ETXTBSY race, not a hypothetical one.
stub_mise() {
  local dir
  dir="$(mktemp -d "$TMP/bin.XXXXXX")"
  cat >"$dir/mise" <<EOF
#!/bin/bash
case " \$* " in
  *" --version "*) printf '%s linux-x64 (2026-10-17)\n' "${2:-$PIN}" ;;
  *" --missing "*) printf '%s' "$1" ;;
  *)               printf 'go  1.27.1  ~/.config/mise/config.toml  latest\n' ;;
esac
EOF
  chmod +x "$dir/mise"
  PATH="$dir:$PATH"
}

wait_for() {
  for _ in $(seq 1 50); do
    eval "$1" && return 0
    sleep 0.1
  done
  echo "timed out waiting for: $1" >&2
  return 1
}

# A background job is forked before the script returns, so right after a run
# it is either still running or has written its result. Run on a
# fake_checkout copy, whose path no other test's script shares.
spawned_nothing() {
  # Not `! pgrep`: bash does not stop on a negated command that is not the last.
  if pgrep -f -- "$SCRIPT" >/dev/null; then echo "a background job is running" >&2; false; fi
  [ ! -f "$CACHE/mise_missing" ]
}

@test "warns once the background run has seen missing tools" {
  stub_mise 'go    1.27.1 (missing)  ~/.config/mise/config.toml  latest
node  26.8.2 (missing)  ~/.config/mise/config.toml  latest'

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]                      # first run has nothing cached yet
  wait_for '[ -s "$CACHE/mise_missing" ]'

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[mise]"* ]]
  [[ "$output" == *"2 tool"* ]]
  [[ "$output" == *"mise install"* ]]
}

@test "stays silent when nothing is missing" {
  stub_mise ''
  run "$SCRIPT"
  wait_for '[ -f "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "installing the tools clears the warning on the next shell" {
  stub_mise 'go 1.27.1 (missing) config latest'
  run "$SCRIPT"; wait_for '[ -s "$CACHE/mise_missing" ]'
  run "$SCRIPT"; [[ "$output" == *"[mise]"* ]]
  # The run above still has its own job going; finishing after the next one,
  # it would put the warning back.
  wait_for_jobs

  stub_mise ''
  run "$SCRIPT"; wait_for '[ ! -s "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [ -z "$output" ]
}

# A checkout of its own: the pin warning reads git state next to the script.
# $1 non-empty leaves mise.lock rewritten, as a workstation's `mise lock` does.
fake_checkout() {
  local repo="$TMP/repo"
  mkdir -p "$repo/bin"
  cp "$SCRIPT" "$REPO_ROOT/bin/install_check_tools.sh" "$repo/bin/"
  printf 'version = 1\n' >"$repo/mise.lock"
  git -C "$repo" init -q
  git -C "$repo" add -A
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
    git -C "$repo" commit -q -m init
  [ -n "${1:-}" ] && printf 'version = 2\n' >"$repo/mise.lock"
  SCRIPT="$repo/bin/mise_missing_check.sh"
}

@test "a mise other than CI's pin that rewrote mise.lock warns, naming both" {
  fake_checkout rewritten
  stub_mise '' 2026.9.1
  run "$SCRIPT"; wait_for '[ -s "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rewritten by 2026.9.1, CI pins $PIN"* ]]
}

@test "a mise other than CI's pin is silent while mise.lock is untouched" {
  fake_checkout
  stub_mise '' 2026.9.1
  run "$SCRIPT"; wait_for '[ -f "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [ -z "$output" ]
}

@test "missing tools and a version drift are both reported" {
  fake_checkout rewritten
  stub_mise 'go 1.27.1 (missing) config latest' 2026.9.1
  run "$SCRIPT"; wait_for '[ -s "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [[ "$output" == *"1 tool"* ]]
  [[ "$output" == *"rewritten by 2026.9.1"* ]]
}

@test "no pin to compare against is silent" {
  mkdir -p "$TMP/nopin"
  cp "$SCRIPT" "$TMP/nopin/"
  stub_mise '' 2026.9.1
  run "$TMP/nopin/mise_missing_check.sh"; wait_for '[ -f "$CACHE/mise_missing" ]'
  run "$TMP/nopin/mise_missing_check.sh"
  [ -z "$output" ]
}

@test "a mise too old for --missing is silent, not noisy" {
  # Exits non-zero on stderr, like an unknown flag.
  cat >"$STUB_DIR/mise" <<'EOF'
#!/bin/bash
echo "error: unexpected argument '--missing'" >&2
exit 1
EOF
  chmod +x "$STUB_DIR/mise"

  run "$SCRIPT"
  wait_for '[ -f "$CACHE/mise_missing" ]'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "no mise on PATH is silent and spawns nothing" {
  fake_checkout
  # Set on the run only: clobbering PATH takes rm away from teardown too.
  run env PATH="$STUB_DIR:/usr/bin:/bin" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  spawned_nothing
}

@test "DOTFILES_NO_MISE_CHECK short-circuits with no output" {
  fake_checkout
  stub_mise 'go 1.27.1 (missing) config latest'
  DOTFILES_NO_MISE_CHECK=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  spawned_nothing
}
