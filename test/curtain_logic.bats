#!/usr/bin/env bats

# The Curtain spoon's rules run in plain LuaJIT, so CI checks them without a Mac or Hammerspoon.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "curtain logic: every rule holds" {
    run luajit test/curtain_logic_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "curtain extras: every opt-in rule holds" {
    run luajit test/curtain_extras_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "doneEarly finishes a paused task without skipping the nightly end" {
    luajit - <<'LUA'
hs = {
   canvas = { windowLevels = { floating = 1 } },
   keycodes = { map = { escape = 53, ["return"] = 36 } },
   alert = { show = function() end },
}
local curtain = dofile("hammerspoon/Spoons/Curtain.spoon/init.lua")
curtain.stateDir = assert(os.getenv("BATS_TEST_TMPDIR"))
curtain.ensureState = function() end
curtain.tz, curtain.canvases = 0, {}
local deadline = os.time() + 3600
curtain.s = { deadline = deadline, from = "daily", paused = 300, paused_at = os.time() }
local done
function curtain:log(event, detail)
   if event == "done" then done = detail end
end
curtain:doneEarly(false)
assert(done and done:match("^paused ") and not curtain.s.paused)
assert(curtain.s.deadline == deadline and curtain.s.from == "daily")
LUA
    [ ! -e "$BATS_TEST_TMPDIR/daily-skip" ]
}
