#!/usr/bin/env bats

# The quick terminal's placement and paste rules run in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "quick term: every rule holds" {
    run luajit test/quick_term_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}
