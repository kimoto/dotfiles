#!/usr/bin/env bats

# Tests for bin/lint_shell.sh, which checks shell scripts (bash -n syntax +
# shellcheck). Fixtures are passed as explicit arguments, so no git state is
# involved and the script never falls back to scanning the repo. Mirrors
# lint_bash.bats / lint_zsh.bats so the shared lint gates all stay covered.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  SCRIPT="$REPO_ROOT/bin/lint_shell.sh"
  TMP="$(mktemp -d)"
}

teardown() {
  rm -rf "$TMP"
}

@test "accepts a clean shell script" {
  printf '#!/bin/bash\nset -euo pipefail\necho "hello"\n' >"$TMP/good.sh"
  run "$SCRIPT" "$TMP/good.sh"
  [ "$status" -eq 0 ]
}

@test "rejects a script with a bash syntax error" {
  printf '#!/bin/bash\nif [ -n "$1" ]; then\n  echo hi\n' >"$TMP/bad.sh"   # missing fi
  run "$SCRIPT" "$TMP/bad.sh"
  [ "$status" -ne 0 ]
}

@test "rejects a script with a shellcheck violation" {
  # Syntactically valid, but SC2086 (unquoted variable expansion).
  printf '#!/bin/bash\nfiles=$1\nls $files\n' >"$TMP/sc.sh"
  run "$SCRIPT" "$TMP/sc.sh"
  [ "$status" -ne 0 ]
}

@test "rejects an unbraced variable followed by non-ASCII text" {
  # Passes shellcheck, yet aborts under macOS's bash 3.2 in a UTF-8 locale.
  printf '#!/bin/sh\nset -u\nsize=1k\necho "$size\343\200\202"\n' >"$TMP/mb.sh"
  run "$SCRIPT" "$TMP/mb.sh"
  [ "$status" -ne 0 ]
  printf '#!/bin/sh\nset -u\nsize=1k\necho "${size}\343\200\202"\n' >"$TMP/mb.sh"
  run "$SCRIPT" "$TMP/mb.sh"
  [ "$status" -eq 0 ]
}

@test "fails the batch if any one file is broken" {
  printf '#!/bin/bash\necho ok\n' >"$TMP/ok.sh"
  printf '#!/bin/bash\ncase $x in\n' >"$TMP/nope.sh"   # missing patterns/esac
  run "$SCRIPT" "$TMP/ok.sh" "$TMP/nope.sh"
  [ "$status" -ne 0 ]
}

@test "skips arguments that no longer exist (staged deletion)" {
  run "$SCRIPT" "$TMP/deleted.sh"
  [ "$status" -eq 0 ]
}

# No arguments lints the tracked scripts of the checkout the script sits in.
# A copy in a fixture repo, not this one: CI's "Lint shell scripts" step and
# the pre-commit hook already lint this repo, and doing it again here took
# about 14 s a suite run.
@test "no arguments lints every tracked script and nothing untracked" {
  mkdir "$TMP/bin"
  cp "$SCRIPT" "$REPO_ROOT/bin/lint_lib.sh" "$TMP/bin/"
  printf '#!/bin/bash\necho "hello"\n' >"$TMP/good.sh"
  printf '#!/bin/bash\ncase $x in\n' >"$TMP/broken.sh"   # missing patterns/esac
  git -C "$TMP" init -q
  git -C "$TMP" add bin good.sh
  run "$TMP/bin/lint_shell.sh"
  [ "$status" -eq 0 ]
  git -C "$TMP" add broken.sh
  run "$TMP/bin/lint_shell.sh"
  [ "$status" -ne 0 ]
}
