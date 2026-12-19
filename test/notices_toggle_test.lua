-- The decision in hammerspoon/notices_toggle.lua in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/notices_toggle_test.lua (test/notices.bats does).
-- Hammerspoon puts its config dir on the module path.
package.path = "hammerspoon/?.lua;" .. package.path
local O = dofile("hammerspoon/notices_toggle.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

-- A machine's own ~/.hammerspoon.local that already started Notices wins: a second start would draw twice.
eq("already running, flag set", O.plan(true, true), "none")
eq("already running, no flag", O.plan(false, true), "none")
eq("flag set", O.plan(true, false), "start")
eq("no flag: offer the button", O.plan(false, false), "offer")

-- setup() and the button, against a fake hs and a temporary state directory.
local function fakeSetup(flagOn, running)
   local dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p " .. dir)
   if flagOn then io.open(dir .. "/enabled", "w"):close() end
   local calls = { start = 0, reload = 0, bar = nil, items = nil }
   local spoon = { stateDir = dir, bar = running and {} or nil,
                   menu = function() return { { title = "base" } } end,
                   start = function() calls.start = calls.start + 1 end }
   hs = {
      loadSpoon = function() return spoon end,
      reload = function() calls.reload = calls.reload + 1 end,
      alert = { show = function() end },
      fs = { mkdir = function(d) os.execute("mkdir -p " .. d) end,
             attributes = function(path) local f = io.open(path) if f then f:close() return {} end end },
      menubar = { new = function()
         local bar = {}
         function bar:setTitle(t) calls.title = t end
         function bar:setMenu(m) calls.items = m end
         return bar
      end },
   }
   noticesOffBar = nil
   O.setup()
   return calls, spoon, dir
end

local calls, spoon, dir = fakeSetup(false, false)
eq("offer: button shown", calls.title, "📅 off")
eq("offer: nothing started", calls.start, 0)
calls.items[1].fn()
eq("offer: click writes the flag", io.open(dir .. "/enabled") ~= nil, true)
eq("offer: click reloads", calls.reload, 1)

calls, spoon, dir = fakeSetup(true, false)
eq("flag: spoon started", calls.start, 1)
eq("flag: no button", calls.items, nil)
local items = spoon.menu(spoon)
eq("flag: base menu kept", items[1].title, "base")
eq("flag: off item added", items[#items].title, "Notices を無効にする")
items[#items].fn()
eq("flag: off removes the flag", io.open(dir .. "/enabled"), nil)
eq("flag: off reloads", calls.reload, 1)

calls = fakeSetup(true, true)
eq("running: not started again", calls.start, 0)
eq("running: no button", calls.items, nil)

if fails > 0 then os.exit(1) end
print("ok")
