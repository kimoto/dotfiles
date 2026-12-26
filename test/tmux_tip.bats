#!/usr/bin/env bats

# Tests for bin/tmux_tip.sh. A tip that repeats itself gets tuned out, and one
# that never shows leaves the new key unnoticed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/tmux_tip.XXXXXXXX")"
  export TMUX_USAGE_DIR="$WORK"
  TODAY="$(date +%F)"
  mkdir "$WORK/bin"
  # shellcheck disable=SC2016 # expanded when the stand-in runs
  printf '#!/bin/sh\nprintf "%%s\\n" "$*"\n' >"$WORK/bin/tmux"
  chmod +x "$WORK/bin/tmux"
  PATH="$WORK/bin:$PATH"
}

teardown() { rm -rf "$WORK"; }

used() { printf '%s\t%s\t1\n' "$1" "$2" >>"$WORK/usage.tsv"; }
tip() { run "$REPO_ROOT/bin/tmux_tip.sh" client0 "$@"; [ "$status" -eq 0 ]; }

@test "the slow way names the first quick key and counts the showing" {
  tip yank yank
  [[ "$output" == *'@uses  tip-copy-output ;'* ]]
  [[ "$output" == *'-c client0 '*'prefix + Y '* ]]
}

@test "a quick key used once, saved or not yet saved, is never named again" {
  used 2026-01-01 copy-output
  tip yank yank
  [[ "$output" == *'tip-extrakto'* ]]
  tip yank yank extrakto
  [ "$output" = "" ]
}

@test "one tip a day, saved or not yet saved" {
  tip yank yank tip-copy-output yank
  [ "$output" = "" ]
  used "$TODAY" tip-copy-output
  tip yank yank
  [ "$output" = "" ]
}

@test "a tip ignored on three days gives way to the next" {
  used 2026-01-01 tip-copy-output
  used 2026-01-01 tip-copy-output
  used 2026-01-02 tip-copy-output
  tip yank yank
  [[ "$output" == *'tip-copy-output'* ]]
  used 2026-01-03 tip-copy-output
  tip yank yank
  [[ "$output" == *'tip-extrakto'* ]]
}

@test "a use with no row stays quiet" {
  tip zoom zoom
  [ "$output" = "" ]
}

@test "every row names uses .tmux.conf counts" {
  rows="$(sed -n "/<<'ROWS'/,/^ROWS/p" "$REPO_ROOT/bin/tmux_tip.sh" | grep '|')"
  [ -n "$rows" ]
  while IFS='|' read -r slow quick line; do
    grep -qF "@uses \" $slow\"" "$REPO_ROOT/.tmux.conf"
    grep -qF "@uses \" $quick\"" "$REPO_ROOT/.tmux.conf"
    [ -n "$line" ]
  done <<<"$rows"
}

@test "scrolling back with the wheel names the key that jumps to the output's start" {
  tip wheel-scroll wheel-scroll
  [[ "$output" == *'@uses  tip-output-top ;'* ]]
  [[ "$output" == *'prefix + u '* ]]
  tip wheel-scroll wheel-scroll output-top
  [ "$output" = "" ]
}
