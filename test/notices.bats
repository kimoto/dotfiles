#!/usr/bin/env bats

# The Notices spoon's rules run in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.
# The drawing and the calendar helper are only checked on a Mac.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "notices logic: every rule holds" {
    run luajit test/notices_logic_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "notices toggle: the start/offer decision holds" {
    run luajit test/notices_toggle_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}
