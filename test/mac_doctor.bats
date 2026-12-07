#!/usr/bin/env bats

# Tests for bin/mac_doctor.sh: what it reports as missing, and that it changes
# nothing unless answered "y". brew, open and pgrep are stubs; the checkout's
# git state is not exercised (the script runs from a copy outside a work tree).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/repo/bin" "$TMP/repo/hammerspoon/Spoons/Curtain.spoon" \
    "$TMP/repo/hammerspoon/Spoons/Notices.spoon" "$TMP/home" "$TMP/apps" "$TMP/stub"
  cp "$REPO_ROOT/bin/mac_doctor.sh" "$TMP/repo/bin/"
  for cmd in brew open pgrep hidutil; do
    printf '#!/bin/sh\necho "$0 $*" >>"%s/calls"\nexit 1\n' "$TMP" >"$TMP/stub/$cmd"
    chmod +x "$TMP/stub/$cmd"
  done
  # open succeeds so a reload is reported
  printf '#!/bin/sh\necho "open $*" >>"%s/calls"\n' "$TMP" >"$TMP/stub/open"
  printf '#!/bin/sh\necho "brew $*" >>"%s/calls"\n' "$TMP" >"$TMP/stub/brew"
  export PATH="$TMP/stub:$PATH" MAC_DOCTOR_HOME="$TMP/home" MAC_DOCTOR_APPS_DIRS="$TMP/apps"
  SCRIPT="$TMP/repo/bin/mac_doctor.sh"
}

teardown() { rm -rf "$TMP"; }

@test "reports missing apps, unloaded Spoons and the Caps Lock remap" {
  run "$SCRIPT" </dev/null
  [[ "$output" == *"MISS  Ice.app is not installed"* ]]
  [[ "$output" == *"MISS  Spoon Curtain is not loaded"* ]]
  [[ "$output" == *"MISS  no Caps Lock remap"* ]]
}

@test "answered no (or EOF) changes nothing" {
  run "$SCRIPT" </dev/null
  [ ! -e "$TMP/home/.hammerspoon.local" ]
  [ ! -e "$TMP/calls" ] || ! grep -q '^brew install' "$TMP/calls"
}

@test "y installs the missing cask" {
  mkdir "$TMP/apps/Hammerspoon.app"
  run "$SCRIPT" <<<"y"
  grep -q '^brew install --cask jordanbaird-ice' "$TMP/calls"
}

@test "y appends the Spoon line once and reloads" {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  run "$SCRIPT" <<<$'y\ny'
  grep -q 'loadSpoon("Curtain")' "$TMP/home/.hammerspoon.local"
  grep -q 'loadSpoon("Notices")' "$TMP/home/.hammerspoon.local"
  grep -q '^open -g hammerspoon://reload' "$TMP/calls"
  run "$SCRIPT" </dev/null
  [[ "$output" == *"OK    Spoon Curtain is loaded"* ]]
  [ "$(grep -c 'loadSpoon("Curtain")' "$TMP/home/.hammerspoon.local")" = 1 ]
}

@test "everything present reports all good" {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf 'hs.loadSpoon("Curtain")\nhs.loadSpoon("Notices")\n' >"$TMP/home/.hammerspoon.local"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/stub/pgrep"
  run "$SCRIPT" </dev/null
  [[ "$output" == *"All good"* ]]
}
