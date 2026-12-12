-- The rules in hammerspoon/app_toggle.lua in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/app_toggle_test.lua (test/app_toggle.bats does).
local T = dofile("hammerspoon/app_toggle.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

local CLAUDE = "com.anthropic.claudefordesktop"
eq("in front with a window: hide", T.action(CLAUDE, true, CLAUDE), "hide")
eq("in front with no window: open one", T.action(CLAUDE, false, CLAUDE), "open")
eq("another app in front: open", T.action("com.google.Chrome", true, CLAUDE), "open")
eq("nothing in front: open", T.action(nil, false, CLAUDE), "open")

local pressed = { bundleID = CLAUDE, at = 1000 }
eq("by key: just after the press", T.by_key(CLAUDE, pressed, 1000.3), true)
eq("by key: a slow launch still counts", T.by_key(CLAUDE, pressed, 1000 + T.KEY_SECONDS), true)
eq("by key: long after is another way", T.by_key(CLAUDE, pressed, 1000 + T.KEY_SECONDS + 1), false)
eq("by key: the press opened another app", T.by_key("com.google.Chrome", pressed, 1000.3), false)
eq("by key: no press yet", T.by_key(CLAUDE, nil, 1000), false)
eq("by key: a clock that went back", T.by_key(CLAUDE, pressed, 999), false)

eq("hint: a key no other launcher holds", T.should_hint({ sure = true }, 0), true)
eq("hint: a key Raycast may hold, never seen here", T.should_hint({ sure = false }, 0), false)
eq("hint: once a press was seen here", T.should_hint({ sure = false }, 1), true)

local keys, ids = {}, {}
for _, app in ipairs(T.APPS) do
   eq("each key once: " .. app.key, keys[app.key], nil)
   keys[app.key] = true
   ids[T.nudge_id(app)] = true
end
eq("three keys", #T.APPS, 3)
eq("nudge ids are per key", ids["app_toggle.3"], true)

if fails > 0 then os.exit(1) end
print("ok")
