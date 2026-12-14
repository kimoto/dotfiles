-- The Curtain spoon's opt-in rules (hammerspoon/Spoons/Curtain.spoon/extras.lua) in plain Lua.
-- Run from the repo root: luajit test/curtain_extras_test.lua (test/curtain_logic.bats does).
local X = dofile("hammerspoon/Spoons/Curtain.spoon/extras.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

local JST = 9 * 3600
-- 2026-11-22 00:00 JST: midnight UTC of that date, less nine hours
local now = 1795305600 - JST
local nine = now + 9 * 3600

-- Use with no end declared: counted from the first active minute, set after `after`, reset by an end
-- in sight, by being away and by the curtain up.
local A, W = 5 * 60, X.OPEN_WARN
eq("open: starts counting when nothing is declared", X.open_step(nil, nil, nil, 1000, 30, false, A), 970)
eq("open: still counting before the limit", X.open_step(970, nil, nil, 970 + A - 1, 0, false, A), 970)
eq("open: sets an end OPEN_WARN ahead at the limit",
   select(2, X.open_step(970, nil, nil, 970 + A, 0, false, A)), 970 + A + W)
eq("open: the nightly end hours away is not an answer",
   select(2, X.open_step(0, 99999, "daily", A, 0, false, A)), A + W)
eq("open: an end the owner chose, however far, stops it", X.open_step(0, 99999, nil, A, 0, false, A), nil)
eq("open: an automatic end within the hour stops it", X.open_step(0, A + X.OPEN_NEAR, "daily", A, 0, false, A), nil)
eq("open: its own end, once set, counts as declared", X.open_step(nil, A + W, "open", A, 0, false, A), nil)
eq("open: away starts again", X.open_step(0, nil, nil, A, X.OPEN_IDLE, false, A), nil)
eq("open: the curtain up starts again", X.open_step(0, nil, nil, A, 0, true, A), nil)

eq("hold: the open curtain never needs the Esc hold", X.open_needs_hold("open", true), false)
eq("hold: other curtains keep logic.needs_hold", X.open_needs_hold("daily", true), true)

-- The open count across a reload.
eq("resume: seen a minute ago keeps the count", X.open_resume((nine - 600) .. " " .. (nine - 60), nine), nine - 600)
eq("resume: seen OPEN_IDLE ago starts again", X.open_resume((nine - 600) .. " " .. (nine - X.OPEN_IDLE), nine), nil)
eq("resume: no file starts again", X.open_resume(nil, nine), nil)
eq("resume: a time ahead is junk", X.open_resume((nine + 60) .. " " .. nine, nine), nil)

-- Time left at shares of the whole end.
local S = { 0.5, 0.25, 0.1 }
eq("share: half of 30 minutes left", X.share_due(900, 1800, {}, 15, S), 900)
eq("share: a quarter", X.share_due(445, 1800, {}, 15, S), 450)
eq("share: a tenth", X.share_due(180, 1800, {}, 15, S), 180)
eq("share: between marks, nothing", X.share_due(600, 1800, {}, 15, S), nil)
eq("share: once per mark", X.share_due(900, 1800, { [900] = true }, 15, S), nil)
eq("share: too late for the mark", X.share_due(880, 1800, {}, 15, S), nil)
eq("share: a tenth of 20 minutes is the 2-minute mark's", X.share_due(120, 1200, {}, 15, S), nil)
eq("share: no span, nothing", X.share_due(900, nil, {}, 15, S), nil)
eq("share: none asked, nothing", X.share_due(900, 1800, {}, 15, nil), nil)

if fails > 0 then os.exit(1) end
print("ok")
