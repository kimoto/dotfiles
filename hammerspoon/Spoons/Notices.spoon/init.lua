--- === Notices ===
---
--- Quiet, visible notices drawn on screen. (1) An urgent calendar event (a title with one of
--- logic.lua's URGENT_MARKS) covers every screen until clicked. (2) One minute before any other event
--- starts, the edge of every screen glows for a few seconds. (3) When the Curtain spoon's curtain goes
--- up, the Guide spoon points at the next step (state dir file `next`). (4) On the first wake of a day
--- the Guide spoon shows a card (file `today`). (5) A small badge in a screen corner counts items
--- waiting for an answer (file `pending`).
---
--- Nothing here opens a network connection: events come from a local read through EventKit
--- (cal_events.swift, built once on first start), the rest from files other jobs write in the state
--- dir. Rules: logic.lua. The calendar permission (full access, which includes writing; reading events
--- needs it) belongs to the helper app NoticesCal, shown under Privacy > Calendars.
---
--- Opt in per machine, in ~/.hammerspoon.local:
---   local notices = hs.loadSpoon("Notices")
---   notices:start()
---   notices:afterCurtain(curtain, guide)   -- optional; both are the started spoons
---   notices:morning(guide)                 -- optional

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
-- Where the Curtain spoon keeps its state; its next-task file is read as a fallback next step.
obj.curtainStateDir = os.getenv("HOME") .. "/.local/state/curtain"
obj.binDir = os.getenv("HOME") .. "/.local/share/notices"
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
local EDGE_COLOR = { red = 1.0, green = 0.55, blue = 0.0 }
local URGENT_COLOR = { red = 0.75, green = 0.08, blue = 0.08, alpha = 0.93 }
-- An urgent cover that nobody clicks must not stay forever (the owner may be away): a minute and a half.
local URGENT_SECONDS = 90
-- About seven blinks, dimming almost to nothing between them: a gentle pulse went unnoticed on the owner's screen.
local EDGE_SECONDS = 8
local EDGE_PULSE_SECONDS = 1.2
local EDGE_RINGS = 20
-- The band is 12% of the shorter screen side: the owner asked for a share, not pixels, so it fits any display.
local EDGE_BAND_RATIO = 0.12
-- The caption outlasts the glow: eight seconds of blinking is too short to read a title, and the
-- event is still a half minute away when it fades.
local CAPTION_SECONDS = 30
local CAPTION_TEXT_SIZE = 30

local function say(...) print("[Notices]", ...) end

-- hs.timer.doAfter returns an object that is collected, and then never fires, once nothing refers to
-- it; keeping each on self until it has fired makes sure its callback runs.
function obj:after(seconds, fn)
   self.pending = self.pending or {}
   local t
   t = hs.timer.doAfter(seconds, function()
      self.pending[t] = nil
      fn()
   end)
   self.pending[t] = true
   return t
end

function obj:firedFile() return self.stateDir .. "/fired.tsv" end

local function mkdirs(path)
   local p = ""
   for part in path:gmatch("[^/]+") do p = p .. "/" .. part; hs.fs.mkdir(p) end
end

-- One line with the time and what happened last, so a person (or a job) can tell from outside whether the
-- spoon loaded and whether the calendar is readable, without opening the Hammerspoon console.
function obj:status(what)
   mkdirs(self.stateDir)
   local f = io.open(self.stateDir .. "/status", "w")
   if f then f:write(os.date("%Y-%m-%dT%H:%M:%S") .. "\t" .. what .. "\n"); f:close() end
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

-- Which events the glow is for, in a dark box at the top centre that does not blink, so it can be read.
-- It takes no clicks either, like the glow. One caption at a time: a new glow redraws it with the
-- events still ahead, so two boxes never stack on each other.
local CAPTION_HEADING = 24
local CAPTION_PAD = 14
function obj:clearCaption()
   if self.caption then deleteAll(self.caption, 0); self.caption = nil end
   if self.captionTimer then self.captionTimer:stop(); self.captionTimer = nil end
end

function obj:showCaption(events)
   local list = L.caption_events(self.captionEvents, events, os.time())
   local text = L.edge_caption(list)
   if not text then return end
   self:clearCaption()
   self.captionEvents = list
   local _, breaks = text:gsub("\n", "")
   -- 1.6, not the usual 1.2: Japanese falls back to Hiragino, whose lines run near 1.5 times the size.
   local bodyHeight = math.floor(CAPTION_TEXT_SIZE * 1.6) * (breaks + 1) + 8
   self.caption = overScreens(function(c, f)
      local band = math.floor(math.min(f.w, f.h) * EDGE_BAND_RATIO)
      local w = math.floor(f.w * 0.6)
      local x, y = math.floor((f.w - w) / 2), band + 12
      local bodyY = y + CAPTION_PAD + CAPTION_HEADING
      c[#c + 1] = { type = "rectangle", action = "fill", fillColor = { white = 0.08, alpha = 0.88 },
                    roundedRectRadii = { xRadius = 14, yRadius = 14 },
                    frame = { x = x, y = y, w = w, h = bodyY - y + bodyHeight + CAPTION_PAD } }
      c[#c + 1] = { type = "text", text = "まもなく始まる予定", textSize = 16,
                    textColor = { red = EDGE_COLOR.red, green = EDGE_COLOR.green, blue = EDGE_COLOR.blue },
                    textAlignment = "center", frame = { x = x, y = y + CAPTION_PAD, w = w, h = CAPTION_HEADING } }
      c[#c + 1] = { type = "text", text = text, textSize = CAPTION_TEXT_SIZE, textColor = { white = 1 },
                    textAlignment = "center", textLineBreak = "truncateTail",
                    frame = { x = x + CAPTION_PAD, y = bodyY, w = w - CAPTION_PAD * 2, h = bodyHeight } }
   end)
   -- Kept on self, not in self.pending, so clearCaption() and stop() can stop it before it fires.
   self.captionTimer = hs.timer.doAfter(CAPTION_SECONDS, function()
      self.captionTimer = nil
      if self.caption then deleteAll(self.caption, 1.0); self.caption = nil end
      self.captionEvents = nil
   end)
end

-- A wide orange glow on the screen edges that breathes, so it catches the eye without taking clicks:
-- the work under it carries on. events are the ones it is for; the caption names them.
function obj:showEdge(events)
   self:showCaption(events)
   local canvases = overScreens(function(c, f)
      -- The band is a share of the shorter side, so it reads the same on any screen size.
      local width = math.floor(math.min(f.w, f.h) * EDGE_BAND_RATIO / EDGE_RINGS)
      width = math.max(width, 2)
      for i = 0, EDGE_RINGS - 1 do
         local inset = i * width
         c[#c + 1] = { type = "rectangle", action = "stroke", strokeWidth = width,
                       strokeColor = { red = EDGE_COLOR.red, green = EDGE_COLOR.green, blue = EDGE_COLOR.blue,
                                       alpha = 0.8 * (1 - i / EDGE_RINGS) ^ 1.5 },
                       frame = { x = inset + width / 2, y = inset + width / 2,
                                 w = f.w - inset * 2 - width, h = f.h - inset * 2 - width } }
      end
      -- A thin white rim at the very edge: the orange alone vanishes on some backgrounds.
      c[#c + 1] = { type = "rectangle", action = "stroke", strokeWidth = 3,
                    strokeColor = { white = 1, alpha = 0.9 },
                    frame = { x = 1.5, y = 1.5, w = f.w - 3, h = f.h - 3 } }
   end)
   local started = hs.timer.secondsSinceEpoch()
   self.pulses = self.pulses or {}
   local pulse
   pulse = hs.timer.doEvery(0.05, function()
      local t = hs.timer.secondsSinceEpoch() - started
      local level = 0.1 + 0.9 * (0.5 + 0.5 * math.sin(t * 2 * math.pi / EDGE_PULSE_SECONDS))
      for _, c in ipairs(canvases) do c:alpha(level) end
   end)
   self.pulses[pulse] = canvases
   self:after(EDGE_SECONDS, function()
      pulse:stop()
      self.pulses[pulse] = nil
      deleteAll(canvases, 1.0)
   end)
end

function obj:recordFired(n)
   self.fired[n.key] = os.time()
   if n.also then self.fired[n.also] = os.time() end
   say(n.kind, n.key)
end

function obj:handleEvents(events)
   local now = os.time()
   self.fired = L.prune(self.fired, now)
   local shown = false
   -- One urgent cover at a time; the edge glow shows alongside it, once for all events due together,
   -- so they share one caption.
   local edges = {}
   for _, n in ipairs(L.due(events, now, self.fired)) do
      if n.kind == "edge" then
         edges[#edges + 1] = n.event
         self:recordFired(n)
      elseif not shown then
         self:showUrgent(n.event)
         self:recordFired(n)
         shown = true
      end
   end
   if #edges > 0 then self:showEdge(edges) end
   self:saveFired()
end

function obj:appPath() return self.binDir .. "/NoticesCal.app" end
function obj:eventsFile() return self.stateDir .. "/events.json" end

local PRIVACY_PANE = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"

-- Runs the helper app (open -W waits for it) and reads the file it wrote. It is launched with `open` so
-- it is its own process in macOS's eyes: only then does the calendar permission prompt appear.
-- A read that has not finished by now is stuck (the helper's own wait is 20 s): `open -W` never returns
-- then, and without this every later poll would return at once and the spoon would go quiet for good.
local POLL_STUCK_SECONDS = 60

function obj:poll()
   if self.task and self.task:isRunning() then
      if os.time() - (self.taskStarted or os.time()) < POLL_STUCK_SECONDS then return end
      self:status("poll stuck, restarting")
      self.task:terminate()
      hs.execute("/usr/bin/pkill -f NoticesCal.app/Contents/MacOS/cal_events")
   end
   if not hs.fs.attributes(self:appPath()) then return end
   mkdirs(self.stateDir)
   -- `open -W` exits 0 whatever the helper did, so an old result must not survive to be read as new.
   os.remove(self:eventsFile())
   self.task = hs.task.new("/usr/bin/open", function(code)
      local f = io.open(self:eventsFile(), "r")
      local raw = f and f:read("*a")
      if f then f:close() end
      local ok, data = pcall(hs.json.decode, raw or "")
      if code ~= 0 or not ok or type(data) ~= "table" then
         self:status("poll failed open=" .. tostring(code))
         return
      end
      if data.error == "timeout" then return self:status("waiting for the calendar permission answer") end
      if data.error then return self:denied() end
      self.denied_ = false
      local events = type(data.events) == "table" and data.events or {}
      self:status("poll ok " .. #events .. " events, " .. tostring(data.calendars) .. " calendars, auth "
         .. tostring(data.auth))
      self:handleEvents(events)
   end, { "-g", "-j", "-W", "-n", "-a", self:appPath(), "--args", self:eventsFile(),
          tostring(self.lookBack), tostring(self.lookAhead) })
   self.taskStarted = os.time()
   self.task:start()
end

-- No calendar permission: say so on the status line, and open the right settings pane once per start.
function obj:denied()
   self:status("calendar access not granted")
   if self.denied_ then return end
   self.denied_ = true
   hs.alert.show("Notices: カレンダーの許可が要ります（設定を開きます）", 6)
   hs.execute("/usr/bin/open '" .. PRIVACY_PANE .. "'")
end

-- Builds the EventKit helper as a small app (once, and again when its source changes). Without it nothing
-- is watched. An ad-hoc signature is enough for a local app; the plist carries the calendar usage text.
function obj:build(done)
   mkdirs(self.binDir)
   local app, src, plist = self:appPath(), HERE .. "/cal_events.swift", HERE .. "/cal_events.plist"
   local bin = app .. "/Contents/MacOS/cal_events"
   local b, s, pl = hs.fs.attributes(bin), hs.fs.attributes(src), hs.fs.attributes(plist)
   if b and s and pl and b.modification >= s.modification and b.modification >= pl.modification then
      return done()
   end
   say("building NoticesCal.app")
   local script = 'set -e; mkdir -p "$1/Contents/MacOS"; cp "$3" "$1/Contents/Info.plist"; '
      .. 'xcrun swiftc -O -o "$1/Contents/MacOS/cal_events" "$2" && codesign -s - --force "$1" '
      .. '|| { rm -f "$1/Contents/MacOS/cal_events"; exit 1; }'
   self.buildTask = hs.task.new("/bin/bash", function(code, _, err)
      -- A failed build still starts the poll: an older app may be there and still works.
      if code ~= 0 then say("build failed (need the Xcode command line tools):", err) end
      done()
   end, { "-c", script, "build", app, src, plist })
   self.buildTask:start()
end

-- The curtain's next-task file decoded, with its modification time; nil when missing, stale or unreadable.
function obj:curtainNext()
   local path = self.curtainStateDir .. "/next.txt"
   local f = io.open(path, "r")
   if not f then return nil end
   local raw = f:read("*a")
   f:close()
   local a = hs.fs.attributes(path)
   if not (a and L.fresh(a.modification, os.time(), L.NEXT_FILE_SECONDS)) then return nil end
   local ok, decoded = pcall(hs.json.decode, raw)
   if not ok or type(decoded) ~= "table" then return nil end
   return decoded, a.modification
end

-- The first usable next step: the plain `next` file here, else the curtain's own next-task file (JSON,
-- written by the job that rebuilds the day's plan). A file older than FRESH_SECONDS is yesterday's.
function obj:nextStep()
   local text, mtime = self:readState("next")
   if text and L.fresh(mtime, os.time(), L.FRESH_SECONDS) then
      local step = L.next_step(text)
      if step then return step end
   end
   local obj2 = self:curtainNext()
   if not obj2 then return nil end
   -- The picker records a chosen task as "<made_at> <title>"; one already chosen is under way.
   local c = io.open(self.curtainStateDir .. "/next-chosen", "r")
   local chosen = c and c:read("*l")
   if c then c:close() end
   if chosen and chosen == tostring(obj2.made_at) .. " " .. tostring(obj2.title) then return nil end
   return L.step_from_object(obj2)
end

-- Runs a Guide command the way Guide's own server does: validated first, so a target gets the shape
-- its follow-the-window logic expects and a long text is cut. True when Guide accepted it.
function obj:guideRun(guide, cmd, args)
   local clean = guide.logic.validate(cmd, args)
   if not clean then return false end
   local ok, res = pcall(guide.run, guide, cmd, clean)
   return ok and res ~= nil
end

-- Points at the next step when the curtain goes up. Guide refuses while the owner has muted it, so a
-- pointer never overrides that; a missing `next` file means nothing is shown.
function obj:afterCurtain(curtain, guide)
   local previous = curtain.onLog
   curtain.onLog = function(what, detail)
      if previous then pcall(previous, what, detail) end
      if not L.after_curtain(what) then return end
      local now = os.time()
      if L.too_soon(self.lastNext, now) then return end
      local step = self:nextStep()
      if not step then return end
      self.lastNext = now
      -- A beat after the curtain is gone, so the pointer is drawn on the real screen.
      self:after(1, function() self:pointAt(guide, step) end)
   end
   self.guide = guide
   return self
end

function obj:pointAt(guide, step)
   local ok = false
   if step.app then
      ok = self:guideRun(guide, "arrow", { target = { app = step.app }, label = step.text, seconds = 60 })
   end
   if not ok then
      self:guideRun(guide, "message", { text = "次: " .. step.text, position = "center", seconds = 60 })
   end
end

function obj:readState(name)
   local path = self.stateDir .. "/" .. name
   local f = io.open(path, "r")
   if not f then return nil end
   local text = f:read("*a")
   f:close()
   local a = hs.fs.attributes(path)
   return text, a and a.modification
end

-- The `today` file, else the card the curtain's next-task file can make (see L.card_from_object).
function obj:morningText()
   local text, mtime = self:readState("today")
   if text then return text, mtime end
   local o, m = self:curtainNext()
   return L.card_from_object(o), m
end

-- Shows the `today` file once, the first time the Mac wakes or unlocks on a day.
function obj:morning(guide)
   self.guide = guide
   self.fired = self.fired or self:loadFired()
   self.morningWatcher = hs.caffeinate.watcher.new(function(ev)
      local w = hs.caffeinate.watcher
      if ev ~= w.systemDidWake and ev ~= w.screensDidUnlock then return end
      local text, mtime = self:morningText()
      local last = self.fired["morning"] and os.date("%Y-%m-%d", self.fired["morning"])
      local card = L.morning_card(text, mtime, os.time(), last)
      if not card then return end
      self.fired["morning"] = os.time()
      self:saveFired()
      -- A few seconds after the unlock, so the card lands on a settled desktop.
      self:after(3, function() self:guideRun(guide, "message", { text = card, position = "center", seconds = 120 }) end)
   end)
   self.morningWatcher:start()
   return self
end

-- A count in the corner of the main screen; it takes no clicks. Redrawn only when the number changes.
function obj:refreshBadge()
   local text, mtime = self:readState("pending")
   if not text then
      local o, m = self:curtainNext()
      if o and tonumber(o.pending) then text, mtime = string.format("%d", o.pending), m end
   end
   local n = L.pending_count(text, mtime, os.time())
   if n == self.badgeCount then return end
   self.badgeCount = n
   if self.badge then self.badge:delete(); self.badge = nil end
   if not n then return end
   local f = hs.screen.primaryScreen():fullFrame()
   local c = hs.canvas.new({ x = f.x + f.w - 64, y = f.y + f.h - 64, w = 52, h = 52 })
   c:level(LEVEL)
   c:behavior({ "canJoinAllSpaces", "stationary" })
   c[1] = { type = "circle", action = "fill", fillColor = { red = 0.95, green = 0.55, blue = 0.1, alpha = 0.92 } }
   c[2] = { type = "text", text = tostring(n), textSize = 26, textColor = { white = 1 }, textAlignment = "center",
            frame = { x = 0, y = 9, w = 52, h = 36 } }
   c:show()
   self.badge = c
end

-- The small settings menu: what the spoon last did, a way to the calendar permission pane, and a read now.
function obj:menu()
   local text = self:readState("status") or "（まだ動いていません）"
   return {
      { title = "Notices: " .. (text:gsub("%s+$", ""):gsub("\t", "  ")), disabled = true },
      { title = "-" },
      { title = "カレンダーの許可を開く", fn = function() hs.execute("/usr/bin/open '" .. PRIVACY_PANE .. "'") end },
      { title = "いま予定を読む", fn = function() self:poll() end },
      { title = "-" },
      -- Each shows the real thing now, so a look at it never waits for a calendar event.
      { title = "試す", menu = self:trialMenu() },
   }
end

-- Items that run the real code paths on demand; each says so when nothing came of it, so silence never
-- reads as "works".
function obj:trialMenu()
   local guide = self.guide
   local function said(ok, what)
      if not ok then hs.alert.show(what .. ": 何も出ませんでした（Guide が消音中か、元のファイルが無い／古い）") end
   end
   -- A trial that fails says so on screen and in the status file: the console is not where an error is read.
   local function guarded(what, fn)
      return function()
         local ok, err = xpcall(fn, debug.traceback)
         if ok then return end
         local first = tostring(err):match("^[^\n]*")
         self:status("trial " .. what .. " error: " .. first)
         hs.alert.show("試す「" .. what .. "」でエラー: " .. first, 8)
      end
   end
   local items = {
      { title = "縁の光（1分前の知らせ）", fn = function()
         self:showEdge({ { title = "試し: 縁の光と予定の題", start = os.time() + 60 } })
      end },
      { title = "赤い全画面（緊急の予定）", fn = function()
         -- A real cover stays: the trial must not replace it and its timer.
         if self.urgent then hs.alert.show("緊急の全画面が出ているので試しません") return end
         self:showUrgent({ title = "試し", start = os.time() + 60 })
      end },
   }
   if guide then
      items[#items + 1] = { title = "次の一手（幕のあと）", fn = function()
         local step = self:nextStep()
         if not step then said(false, "次の一手") return end
         self:pointAt(guide, step)
      end }
      items[#items + 1] = { title = "朝の1枚（today ファイルから）", fn = function()
         local text, mtime = self:morningText()
         local card = L.morning_card(text, mtime, os.time(), nil)
         said(card and self:guideRun(guide, "message", { text = card, position = "center", seconds = 120 }),
              "朝の1枚")
      end }
   end
   for _, item in ipairs(items) do item.fn = guarded(item.title, item.fn) end
   return items
end

function obj:start()
   self.fired = self:loadFired()
   self:status("started")
   self.bar = hs.menubar.new()
   self.bar:setTitle("📅")
   self.bar:setMenu(function() return self:menu() end)
   self:build(function()
      self.timer = hs.timer.doEvery(self.pollSeconds, function() self:poll(); self:refreshBadge() end)
      self:poll()
   end)
   return self
end

function obj:stop()
   if self.timer then self.timer:stop(); self.timer = nil end
   if self.task and self.task:isRunning() then self.task:terminate() end
   -- `open -W` ends with its task, the app does not: stop it so a reload cannot leave two prompts.
   hs.execute("/usr/bin/pkill -f NoticesCal.app/Contents/MacOS/cal_events")
   self:clearUrgent()
   for pulse, canvases in pairs(self.pulses or {}) do pulse:stop(); deleteAll(canvases, 0) end
   self.pulses = nil
   self:clearCaption()
   self.captionEvents = nil
   if self.bar then self.bar:delete(); self.bar = nil end
   self.badgeCount = nil
   if self.badge then self.badge:delete(); self.badge = nil end
   if self.morningWatcher then self.morningWatcher:stop(); self.morningWatcher = nil end
   return self
end

return obj
