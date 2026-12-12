#!/usr/bin/env bats

# The app toggle's rules run in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "app toggle: every rule holds" {
    run luajit test/app_toggle_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}
