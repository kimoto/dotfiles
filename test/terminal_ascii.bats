#!/usr/bin/env bats

# The switch to English runs in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "terminal ascii: English when the terminal comes forward, the old input back on leaving" {
    run luajit test/terminal_ascii_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}
