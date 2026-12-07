#!/usr/bin/env bats

# The NtfyWatch spoon's rules run in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.
# The stream, the notification and the sound are only checked on a Mac.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "ntfywatch logic: every rule holds" {
    run luajit test/ntfywatch_logic_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}
