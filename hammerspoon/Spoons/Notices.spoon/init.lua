--- === Notices ===
---
--- Three ways for this Mac to get the owner's eyes without a sound. (1) An urgent calendar event (a
--- title with one of logic.lua's URGENT_MARKS) covers every screen until clicked. (2) One minute before
--- any other event starts, the edge of every screen glows for a few seconds. (3) A focus timer sits in
--- the menu bar and, when it ends, says what to do next.
---
--- It watches a calendar the Mac already syncs: no network connection of its own is opened, only
--- a local read through EventKit (cal_events.swift, built once on first start). Rules: logic.lua.
---
--- Opt in per machine, in ~/.hammerspoon.local:
---   local notices = hs.loadSpoon("Notices")
---   notices.guide = guide   -- the started Guide spoon, or leave out
---   notices:start()

local obj = {}
obj.__index = obj
obj.name = "Notices"
obj.version = "1.0"
obj.license = "MIT - https://opensource.org/licenses/MIT"

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$")
local L = dofile(HERE .. "/logic.lua")
obj.logic = L

-- Settings. Each one can be changed before start().
obj.stateDir = os.getenv("HOME") .. "/.local/state/notices"
obj.binDir = os.getenv("HOME") .. "/.local/share/notices"
-- The started Guide spoon, used to show the focus timer's closing message; nil falls back to an alert.
obj.guide = nil
-- 20 s: a sync lands an event within a minute, and the edge glow's window is a minute wide, so a
-- slower poll could step over it.
obj.pollSeconds = 20
-- Looking back covers an event that began while a poll was still running; ahead covers the urgent horizon.
obj.lookBack = 300
obj.lookAhead = L.URGENT_HORIZON + 60
-- nil is silent. A name from /System/Library/Sounds (e.g. "Glass") adds a sound to urgent notices only.
obj.urgentSound = nil
-- Shown over app windows and full-screen apps, under the menu bar's own alerts. The Curtain spoon
-- (screenSaver level) stays above this: a notice must never hide the break it exists to protect.
local LEVEL = hs.canvas.windowLevels.overlay
local EDGE_COLOR = { red = 0.30, green = 0.65, blue = 1.0 }
local URGENT_COLOR = { red = 0.75, green = 0.08, blue = 0.08, alpha = 0.93 }
-- An urgent cover that nobody clicks must not stay forever (the owner may be away): a minute and a half.
local URGENT_SECONDS = 90
local EDGE_SECONDS = 6

local function say(...) print("[Notices]", ...) end

function obj:firedFile() return self.stateDir .. "/fired.tsv" end

local function mkdirs(path)
   local p = ""
   for part in path:gmatch("[^/]+") do p = p .. "/" .. part; hs.fs.mkdir(p) end
end

function obj:loadFired()
   local f = io.open(self:firedFile(), "r")
   if not f then return {} end
   local text = f:read("*a")
   f:close()
   return L.parse_fired(text)
end

function obj:saveFired()
   mkdirs(self.stateDir)
   local f = io.open(self:firedFile(), "w")
   if f then f:write(L.format_fired(self.fired)); f:close() end
end

-- Canvas on every screen, so the notice shows on the one the owner is looking at.
local function overScreens(build)
   local canvases = {}
   for _, screen in ipairs(hs.screen.allScreens()) do
      local f = screen:fullFrame()
      local c = hs.canvas.new(f)
      c:level(LEVEL)
      c:behavior({ "canJoinAllSpaces", "stationary" })
      build(c, f)
      c:show(0.15)
      canvases[#canvases + 1] = c
   end
   return canvases
end

local function deleteAll(canvases, fade)
   for _, c in ipairs(canvases) do c:delete(fade or 0) end
end

function obj:clearUrgent()
   if self.urgent then deleteAll(self.urgent, 0.2); self.urgent = nil end
   if self.urgentTimer then self.urgentTimer:stop(); self.urgentTimer = nil end
end

function obj:showUrgent(ev)
   self:clearUrgent()
   local when = os.date("%H:%M", ev.start)
   self.urgent = overScreens(function(c, f)
      c:clickActivating(false)
      c[1] = { type = "rectangle", action = "fill", fillColor = URGENT_COLOR, trackMouseUp = true, id = "cover" }
      c[2] = { type = "text", text = "緊急の予定あり", textSize = 72, textColor = { white = 1 },
               textAlignment = "center", trackMouseUp = true, id = "cover",
               frame = { x = 0, y = f.h / 2 - 90, w = f.w, h = 100 } }
      c[3] = { type = "text", text = when .. " 開始", textSize = 36, textColor = { white = 1 },
               textAlignment = "center", trackMouseUp = true, id = "cover",
               frame = { x = 0, y = f.h / 2 + 20, w = f.w, h = 50 } }
      c[4] = { type = "text", text = "クリックで閉じる", textSize = 16, textColor = { white = 1, alpha = 0.7 },
               textAlignment = "center", trackMouseUp = true, id = "cover",
               frame = { x = 0, y = f.h / 2 + 90, w = f.w, h = 24 } }
      c:mouseCallback(function(_, msg) if msg == "mouseUp" then self:clearUrgent() end end)
   end)
   self.urgentTimer = hs.timer.doAfter(URGENT_SECONDS, function() self:clearUrgent() end)
   if self.urgentSound then
      local s = hs.sound.getByName(self.urgentSound)
      if s then s:play() end
   end
end

-- A glow on the screen edges: nested frames, brighter toward the edge. It takes no clicks, so the
-- work under it carries on.
function obj:showEdge()
   local canvases = overScreens(function(c, f)
      for i = 0, 7 do
         local inset = i * 5
         c[#c + 1] = { type = "rectangle", action = "stroke", strokeWidth = 5,
                       strokeColor = { red = EDGE_COLOR.red, green = EDGE_COLOR.green, blue = EDGE_COLOR.blue,
                                       alpha = 0.55 * (1 - i / 8) },
                       frame = { x = inset + 2.5, y = inset + 2.5, w = f.w - inset * 2 - 5, h = f.h - inset * 2 - 5 } }
      end
   end)
   hs.timer.doAfter(EDGE_SECONDS, function() deleteAll(canvases, 1.0) end)
end

function obj:show(n)
   if n.kind == "urgent" then self:showUrgent(n.event) else self:showEdge() end
   self.fired[n.key] = os.time()
   say(n.kind, n.key)
end

function obj:handleEvents(events)
   local now = os.time()
   self.fired = L.prune(self.fired, now)
   local shown = false
   -- One urgent cover at a time; the edge glow shows alongside it.
   for _, n in ipairs(L.due(events, now, self.fired)) do
      if n.kind == "edge" or not shown then
         self:show(n)
         shown = shown or n.kind == "urgent"
      end
   end
   self:saveFired()
end

function obj:poll()
   if self.task and self.task:isRunning() then return end
   local bin = self.binDir .. "/cal_events"
   if not hs.fs.attributes(bin) then return end
   self.task = hs.task.new(bin, function(code, out, err)
      if code ~= 0 then
         -- Silent otherwise: a missing calendar permission would look like "no events".
         if code ~= self.lastCode then say("cal_events exit " .. tostring(code), err) end
         self.lastCode = code
         return
      end
      self.lastCode = 0
      local ok, events = pcall(hs.json.decode, out)
      if ok and type(events) == "table" then self:handleEvents(events) end
   end, { tostring(self.lookBack), tostring(self.lookAhead) })
   self.task:start()
end

-- Builds the EventKit helper once, and again when its source is newer. Without it nothing is watched.
function obj:build(done)
   mkdirs(self.binDir)
   local bin, src = self.binDir .. "/cal_events", HERE .. "/cal_events.swift"
   local b, s = hs.fs.attributes(bin), hs.fs.attributes(src)
   if b and s and b.modification >= s.modification then return done() end
   say("building cal_events")
   hs.task.new("/usr/bin/xcrun", function(code, _, err)
      if code ~= 0 then say("build failed (need the Xcode command line tools):", err); return end
      done()
   end, { "swiftc", "-O", "-o", bin, src }):start()
end

-- ===== Focus timer =====

function obj:nextText()
   local f = io.open(self.stateDir .. "/next", "r")
   if not f then return nil end
   local text = f:read("*a")
   f:close()
   return L.next_line(text)
end

function obj:focusEnd()
   self.focusUntil = nil
   if self.focusTimer then self.focusTimer:stop(); self.focusTimer = nil end
   self.bar:setTitle("⏱")
   local next = self:nextText()
   local text = "時間です" .. (next and ("\n次: " .. next) or "")
   local shown = false
   if self.guide then
      local ok, res = pcall(self.guide.run, self.guide, "message", { text = text, position = "center", seconds = 120 })
      shown = ok and res ~= nil
   end
   if not shown then hs.alert.show(text, 8) end
   self:showEdge()
end

function obj:focusTick()
   local left = self.focusUntil - os.time()
   if left <= 0 then return self:focusEnd() end
   self.bar:setTitle("⏱ " .. L.clock(left))
end

function obj:focusStart(minutes)
   if not L.focus_ok(minutes) then return end
   self.focusUntil = os.time() + minutes * 60
   if self.focusTimer then self.focusTimer:stop() end
   self.focusTimer = hs.timer.doEvery(1, function() self:focusTick() end)
   self:focusTick()
end

function obj:focusStop()
   self.focusUntil = nil
   if self.focusTimer then self.focusTimer:stop(); self.focusTimer = nil end
   self.bar:setTitle("⏱")
end

function obj:menu()
   local items = {}
   for _, m in ipairs(L.FOCUS_MINUTES) do
      items[#items + 1] = { title = m .. " 分 集中", fn = function() self:focusStart(m) end }
   end
   if self.focusUntil then items[#items + 1] = { title = "止める", fn = function() self:focusStop() end } end
   local next = self:nextText()
   items[#items + 1] = { title = "-" }
   items[#items + 1] = { title = next and ("次: " .. next) or "次にやることは未設定", disabled = true }
   return items
end

function obj:start()
   self.fired = self:loadFired()
   self.bar = hs.menubar.new()
   self.bar:setTitle("⏱")
   self.bar:setMenu(function() return self:menu() end)
   self:build(function()
      self.timer = hs.timer.doEvery(self.pollSeconds, function() self:poll() end)
      self:poll()
   end)
   return self
end

function obj:stop()
   if self.timer then self.timer:stop(); self.timer = nil end
   if self.task and self.task:isRunning() then self.task:terminate() end
   self:focusStop()
   self:clearUrgent()
   if self.bar then self.bar:delete(); self.bar = nil end
   return self
end

return obj
