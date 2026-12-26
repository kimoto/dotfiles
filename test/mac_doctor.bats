#!/usr/bin/env bats

# Tests for bin/mac_doctor.sh: what it reports as missing, and that it changes
# nothing unless answered "y". brew, open and pgrep are stubs; the script runs from
# a copy outside a work tree, so the dotfiles-behind check runs only in the cases
# that turn that copy into a clone.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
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
  [ "$(cat "$TMP/home/.hammerspoon.local")" = $'hs.loadSpoon("Curtain"):start()\nhs.loadSpoon("Notices"):start()' ]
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

@test "a last line without a newline does not swallow the appended line" {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf -- '-- my notes' >"$TMP/home/.hammerspoon.local"
  run "$SCRIPT" <<<$'y\ny'
  [ "$(head -1 "$TMP/home/.hammerspoon.local")" = "-- my notes" ]
  grep -q '^hs.loadSpoon("Curtain"):start()$' "$TMP/home/.hammerspoon.local"
}

@test "a commented-out loadSpoon does not count as loaded" {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf -- '-- hs.loadSpoon("Curtain")\nhs.loadSpoon("Notices")\n' >"$TMP/home/.hammerspoon.local"
  run "$SCRIPT" </dev/null
  [[ "$output" == *"MISS  Spoon Curtain is not loaded"* ]]
  [[ "$output" == *"OK    Spoon Notices is loaded"* ]]
}

@test "a top-level return in the local file is left alone" {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf 'return {}\n' >"$TMP/home/.hammerspoon.local"
  run "$SCRIPT" <<<$'y\ny'
  [ "$(cat "$TMP/home/.hammerspoon.local")" = "return {}" ]
  [[ "$output" == *"top-level return"* ]]
}

@test "exits 1 while something is missing and 0 when all is well" {
  run "$SCRIPT" </dev/null
  [ "$status" -eq 1 ]
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf 'hs.loadSpoon("Curtain")\nhs.loadSpoon("Notices")\n' >"$TMP/home/.hammerspoon.local"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/stub/pgrep"
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
}

nothing_missing() {
  mkdir "$TMP/apps/Hammerspoon.app" "$TMP/apps/Ice.app"
  printf 'hs.loadSpoon("Curtain")\nhs.loadSpoon("Notices")\n' >"$TMP/home/.hammerspoon.local"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/stub/pgrep"
}

# The copy becomes a checkout of main that tracks $TMP/origin.git.
make_clone() {
  local git=(git -C "$TMP/repo" -c user.name=t -c user.email=t@t)
  git init -q --bare "$TMP/origin.git"
  "${git[@]}" init -q
  "${git[@]}" checkout -q -b main
  "${git[@]}" add -A
  "${git[@]}" commit -q -m one
  "${git[@]}" remote add origin "$TMP/origin.git"
  "${git[@]}" push -q -u origin main
}

@test "a checkout level with its upstream is up to date" {
  nothing_missing
  make_clone
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK    dotfiles is up to date"* ]]
  [[ "$output" == *"All good"* ]]
}

@test "a branch with no upstream is reported as not compared, not as up to date" {
  nothing_missing
  make_clone
  git -C "$TMP/repo" checkout -q --no-track -b topic
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP  dotfiles: no upstream branch, not compared"* ]]
  [[ "$output" != *"up to date"* ]]
  [[ "$output" == *"Nothing missing, but 1 item(s) not checked"* ]]
}

@test "a detached HEAD is reported as not compared, not as up to date" {
  nothing_missing
  make_clone
  git -C "$TMP/repo" checkout -q --detach
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP  dotfiles: no upstream branch, not compared"* ]]
  [[ "$output" != *"up to date"* ]]
}

@test "an origin that cannot be reached is not called good" {
  nothing_missing
  make_clone
  rm -rf "$TMP/origin.git"
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP  dotfiles: offline, not compared"* ]]
  [[ "$output" != *"All good"* ]]
}

@test "something missing still exits 1 when the checkout was not compared" {
  make_clone
  git -C "$TMP/repo" checkout -q --detach
  run "$SCRIPT" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"item(s) need attention"* ]]
}

@test "a git that cannot answer is reported as not compared, with its reason" {
  nothing_missing
  make_clone
  printf '#!/bin/sh\necho "fatal: detected dubious ownership in repository" >&2\nexit 128\n' >"$TMP/stub/git"
  chmod +x "$TMP/stub/git"
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP  dotfiles: git could not answer, not compared (fatal: detected dubious ownership"* ]]
  [[ "$output" == *"Nothing missing, but 1 item(s) not checked"* ]]
}

@test "a copy that is not a checkout has nothing to compare, whatever git says" {
  nothing_missing
  printf '#!/bin/sh\nexit 128\n' >"$TMP/stub/git"
  chmod +x "$TMP/stub/git"
  run "$SCRIPT" </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"SKIP"* ]]
  [[ "$output" == *"All good"* ]]
}
