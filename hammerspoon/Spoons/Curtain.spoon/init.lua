--- === Curtain ===
---
--- At an end time the owner sets, covers every screen with a dark curtain so a
--- session that should have ended stops being visible. Nothing is closed: apps
--- and unsaved work stay as they are under it. Going on is one number key that says how many more
--- minutes (the owner's estimate, logged); the curtain comes back then while the Mac is still in
--- use. From the third lift of the same end, or the first of an automatic one, Esc must be held
--- first (longer each time), so a chain of reflex presses is not enough. Rules: logic.lua.
---
--- Focus (optional): until the end time, every app but the listed ones is dimmed, so only the work
--- in hand stays in sight. Clicks go through the dimming; it hides, it does not lock. ⌃⌥⌘F or the
--- menu starts it on the app in front, and ⌃⌥⌘F ends it; an extension calls focus().
---
--- Opt in per machine, in ~/.hammerspoon.local:
---   hs.loadSpoon("Curtain"):start()
--- Settings go between loadSpoon and start (see the fields below). A machine
--- with its own additions (requests from elsewhere, its own automatic ends) uses the
--- methods marked "for extensions" instead of copying this file.

local obj = {}
obj.__index = obj
obj.name = "Curtain"
obj.version = "1.0"
obj.license = "MIT - https://opensource.org/licenses/MIT"

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$")
local L = dofile(HERE .. "/logic.lua")
obj.logic = L
local X = dofile(HERE .. "/extras.lua")
obj.extras = X

-- Settings. Each one can be changed before start().
-- Where the end time, the log and the files below live. Kept across reloads and restarts.
obj.stateDir = os.getenv("HOME") .. "/.local/state/curtain"
-- Seconds the owner's clock is ahead of UTC; nil takes this Mac's zone at start.
obj.utcOffset = nil
-- Extra "end at this time" menu rows with a note, e.g. { { "18:50", "before dinner" } }.
obj.marks = {}
-- Fixed daily ends when stateDir/daily-end does not exist (logic.daily_ends format), e.g. "daily 23:45".
-- nil turns them off; an empty daily-end file also does.
obj.dailyDefault = nil
-- Menu header note for an automatic end, by its from; daily is built in.
obj.fromLabels = {}
-- function(now), each tick before the curtain decides: a machine's own automatic ends go here.
obj.onStep = nil
-- function(what, detail), after each log line: an extension that sends events elsewhere goes here.
-- Its errors are caught, so a sender that fails cannot stop the curtain.
obj.onLog = nil
-- function() returning the one task to start now, or nil: { text, subText, minutes, url, chosen }. Shown
-- first in the time picker when nothing is typed; choosing it sets the end minutes on, calls chosen (so
-- the extension can stop offering it) and opens url.
-- Its errors are caught, so the picker still opens.
obj.pickerTop = nil
-- Automatic ends a later poll may replace with an earlier one; removing one by hand skips it
-- (stateDir/<from>-skip) so the same end is not set again. An extension with its own polled
-- source adds it here, e.g. polled.calendar = true (daily is always polled). Such a
-- source must never set an end later than dailyEnd(), or the daily check swaps the two back
-- and forth each tick.
obj.polled = { daily = true }
-- An automatic end (the end of the night) asks for the Esc hold from its first lift, not only from
-- the third: it is there to be kept. false treats it like a chosen end.
obj.holdAuto = true
-- How dark focus makes the apps it does not keep in the light: dim enough to stop reading them, not
-- a curtain, which stays the only thing that stops work.
obj.focusDim = 0.92

-- Opt-in additions (rules in extras.lua). Each stays off until set, so a machine that only loads the
-- Spoon keeps the plain curtain.
-- Seconds of use with no end declared before the curtain sets one extras.OPEN_WARN ahead, as "open":
-- it asks how long this goes on. nil: off.
obj.openAfter = nil
-- function(stop), just after an open end is set: an extension that dresses it up goes here.
-- Its errors are caught.
obj.onOpen = nil
-- Shares of the whole end at which the meter beside the pointer also flashes, e.g. { 0.5, 0.25, 0.1 }.
obj.shareMarks = nil
-- { mods, key }: a hotkey that shows the time left beside the pointer for a moment.
obj.peekKey = nil

local JST_FALLBACK = 9 * 3600
local ESC = hs.keycodes.map["escape"]
-- Enter on the main keyboard and on the keypad says the work is done (L.DONE).
local ENTER = { [hs.keycodes.map["return"]] = true }
if hs.keycodes.map["padenter"] then ENTER[hs.keycodes.map["padenter"]] = true end
-- Number keys, top row and keypad, to the number they type, for the questions after the hold.
local DIGITS = {}
for i = 1, 9 do
   for _, name in ipairs({ tostring(i), "pad" .. i }) do
      local code = hs.keycodes.map[name]
      if code then DIGITS[code] = i end
   end
end
local NEAR_SECONDS = 15 * 60
-- Six cells: readable at a glance, and short enough for a crowded menu bar.
local BAR_CELLS = 6
-- A polled end was armed whenever the Mac got to it, so its bar covers the last hour only.
local AUTO_BAR_SECONDS = 3600
-- Within the last hour the menu bar counts down to the second; further out, the end time.
local COUNTDOWN_SECONDS = 3600
-- A few weeks of evenings, and at most LOG_TRIM_BYTES/2, so a copy of it stays small.
local LOG_KEEP = 2000
local LOG_TRIM_BYTES = 300 * 1000

local function path(self, name) return self.stateDir .. "/" .. name end

-- This Mac's offset now, from %z ("+0900"), so a DST change is followed at the next tick.
local function localOffset()
   local sign, h, m = os.date("%z"):match("^([+-])(%d%d)(%d%d)$")
   if not sign then return JST_FALLBACK end
   return (sign == "-" and -1 or 1) * (tonumber(h) * 3600 + tonumber(m) * 60)
end

function obj:refreshOffset() self.tz = self.utcOffset or localOffset() end

function obj:clock(t) return os.date("!%H:%M", t + self.tz) end

-- For extensions: make stateDir (and its parents) exist.
function obj:ensureState()
   local p = ""
   for part in self.stateDir:gmatch("[^/]+") do
      p = p .. "/" .. part
      hs.fs.mkdir(p)
   end
end

-- For extensions: one tab-separated line (owner's time, event, detail) in stateDir/log.tsv, so a later
-- look can tell "it never came" from "it was lifted".
function obj:log(what, detail)
   self:ensureState()
   local f = io.open(self:logFile(), "a")
   if f then
      local z = math.abs(self.tz)
      f:write(os.date("!%Y-%m-%dT%H:%M:%S", os.time() + self.tz)
         .. string.format("%s%02d:%02d", self.tz < 0 and "-" or "+", math.floor(z / 3600), math.floor(z % 3600 / 60))
         .. "\t" .. what .. "\t" .. tostring(detail or ""):gsub("[\t\n]", " ") .. "\n")
      f:close()
   end
   if self.onLog then pcall(self.onLog, what, detail) end
end

function obj:logFile() return path(self, "log.tsv") end

function obj:trimLog()
   local file = self:logFile()
   local f = io.open(file, "r")
   if not f then return end
   local lines = {}
   for l in f:lines() do lines[#lines + 1] = l end
   f:close()
   local first, bytes = #lines + 1, 0
   while first > 1 and #lines - first + 1 < LOG_KEEP and bytes + #lines[first - 1] + 1 <= LOG_TRIM_BYTES / 2 do
      first = first - 1; bytes = bytes + #lines[first] + 1
   end
   if first == 1 then return end
   -- Through a temp file, so a reload mid-write cannot leave (and let anyone copy) a cut log.
   f = io.open(file .. ".tmp", "w")
   if not f then return end
   for i = first, #lines do f:write(lines[i] .. "\n") end
   f:close()
   os.rename(file .. ".tmp", file)
end

local function readLine(p)
   local f = io.open(p, "r")
   if not f then return nil end
   local l = f:read("*l"); f:close()
   return (l and l ~= "") and l or nil
end

function obj:saveDeadline()
   if self.previewing then return end -- a preview's made-up end must never reach the file
   self:ensureState()
   local s = self.s
   if s.deadline then
      -- Lines: end, snooze (so a reload during it does not bring the curtain straight back), from,
      -- when the end was set (the start of the menu bar's bar), and how often it was lifted.
      local f = io.open(path(self, "deadline"), "w")
      if f then
         f:write(tostring(s.deadline) .. "\n" .. tostring(s.snooze_until or "") .. "\n" .. (s.from or "") .. "\n"
            .. tostring(s.set_at or "") .. "\n" .. tostring(s.lifts or 0) .. "\n")
         f:close()
      end
   else
      os.remove(path(self, "deadline"))
   end
end

function obj:loadDeadline()
   local f = io.open(path(self, "deadline"), "r")
   if not f then return end
   local t = tonumber(f:read("*l") or "")
   local z = tonumber(f:read("*l") or "")
   local from = f:read("*l")
   local set_at = tonumber(f:read("*l") or "")
   local lifts = tonumber(f:read("*l") or "")
   f:close()
   if t and os.time() - t < L.STALE_SECONDS then
      local s = self.s
      s.deadline, s.snooze_until, s.from, s.set_at = t, z, L.auto_from(from) and from or nil, set_at
      s.lifts = lifts
   end
end

-- A pause outlives a reload, like the end time.
function obj:savePaused()
   self:ensureState()
   local s = self.s
   if not s.paused then os.remove(path(self, "paused")); return end
   local f = io.open(path(self, "paused"), "w")
   if f then
      f:write(tostring(s.paused) .. "\n" .. tostring(s.paused_at) .. "\n" .. tostring(s.paused_total or "") .. "\n")
      f:close()
   end
end

function obj:loadPaused()
   local f = io.open(path(self, "paused"), "r")
   if not f then return end
   local left, at = tonumber(f:read("*l") or ""), tonumber(f:read("*l") or "")
   local total = tonumber(f:read("*l") or "")
   f:close()
   if left and at and os.time() - at < L.STALE_SECONDS then
      self.s.paused, self.s.paused_at, self.s.paused_total = left, at, total
   else
      os.remove(path(self, "paused"))
   end
end

function obj:setText(sub)
   for _, c in ipairs(self.canvases) do c[3].text = sub end
end

-- A key that will act, pressed before the keys count, says when it will; then the hint comes back.
function obj:tooSoon(shownFor, name)
   self:setText("あと " .. L.grace_left(shownFor, self.idleAtShow) .. " 秒で " .. name .. " が効きます")
   if self.graceTimer then self.graceTimer:stop() end
   self.graceTimer = hs.timer.doAfter(L.key_wait(self.idleAtShow) - shownFor, function()
      self.graceTimer = nil
      if self.s.shown and not self.holdTimer then self:setText(self:hint()) end
   end)
end

-- Whether a number key alone goes on now, with no Esc hold first.
function obj:quick()
   return not X.open_needs_hold(self.s.from, L.needs_hold(self.s.lifts, L.auto_from(self.s.from), self.holdAuto))
end

-- The line under the end: the choices, or the Esc hold that comes first (logic.hint_line).
function obj:hint()
   return L.hint_line(self:quick(), self.asking, L.can_finish(self.s.from), L.hold_seconds(self.s.lifts))
end

-- The line under the clock: the end and how long ago it was.
function obj:subLine()
   local d = self.s.deadline
   if not d then return "" end
   return L.sub_line(self:clock(d), L.past(os.time(), d))
end

local HIDDEN = { alpha = 0 }
-- Main-task chips are blue, the side track amber: told apart by colour before the label is read.
local CHIP_COLORS = {
   [L.MAIN] = { red = 0.25, green = 0.45, blue = 0.85, alpha = 0.9 },
   [L.SIDE] = { red = 0.85, green = 0.6, blue = 0.15, alpha = 0.9 },
}

-- The big clock is the time now, so a curtain left up still tells the time.
function obj:refreshClock()
   local now, sub = self:clock(os.time()), self:subLine()
   local chips = L.chips_shown(self:quick(), self.asking)
   local d = self.s.deadline
   -- Whole seconds of lateness only matter by the minute, so the tint is rounded: a canvas redraws on every
   -- assignment, and a clock written every second on every screen was a cost for no change.
   local tint = d and L.clock_color(os.time() - (os.time() - d) % 30, d) or nil
   local tintKey = tint and string.format("%.2f %.2f %.2f", tint.red, tint.green, tint.blue) or ""
   for _, c in ipairs(self.canvases) do
      if c[2].text ~= now then c[2].text = now end
      if c[6].text ~= sub then c[6].text = sub end
      if tint and self.tintKey ~= tintKey then c[2].textColor = tint end
      if self.chipsOn ~= chips then
         for i = 1, #L.EXTENDS do
            c[7 + 2 * i - 1].fillColor = chips and CHIP_COLORS[L.EXTENDS[i].track] or HIDDEN
            c[7 + 2 * i].textColor = chips and { white = 1 } or HIDDEN
         end
      end
   end
   self.tintKey, self.chipsOn = tintKey, chips
end

-- The ring under the hint shows how much of the Esc hold is still to go: a full circle at the
-- press that empties until the lift. nil hides it (Esc released, or not held yet).
local RING_COLOR = { white = 0.9, alpha = 0.9 }
local RING_TRACK = { white = 0.3, alpha = 0.6 }
function obj:setRing(share)
   for _, c in ipairs(self.canvases) do
      c[4].strokeColor = share and RING_TRACK or HIDDEN
      c[5].strokeColor = share and share > 0 and RING_COLOR or HIDDEN
      -- Just short of 360: an arc whose ends meet may draw as nothing rather than a full circle.
      if share and share > 0 then c[5].endAngle = 359.9 * share end
   end
end

function obj:stopHold()
   if self.holdTimer then self.holdTimer:stop(); self.holdTimer = nil end
   self:setRing(nil)
end

function obj:hide()
   for _, c in ipairs(self.canvases) do c:delete() end
   self.canvases = {}
   self:stopHold()
   if self.clockTimer then self.clockTimer:stop(); self.clockTimer = nil end
   if self.graceTimer then self.graceTimer:stop(); self.graceTimer = nil end
   self.asking = nil
   if self.escTap and not self.drainTimer then self.escTap:stop() end
   self.s.shown = false
end

function obj:stopDrain()
   if self.drainTimer then self.drainTimer:stop(); self.drainTimer = nil end
   self.draining = nil
   if self.escTap and not self.s.shown then self.escTap:stop() end
end

-- After the hold: the number keys now choose how long.
function obj:ask()
   self.asking = true
   self:refreshClock()
   if not self.holdTimer then self:setText(self:hint()) end
end

-- Lifts the curtain for extension e (nil when no key chose one) and logs it, or `detail` instead.
function obj:lift(e, detail)
   local after = hs.timer.absoluteTime() / 1e9 - (self.shownAt or 0)
   self:log("lift", detail or L.extend_detail(e, (self.s.lifts or 0) + 1, after))
   self:drainHeld()
   self:hide()
   self.s.snooze_until = os.time() + (e and e.minutes * 60 or L.SNOOZE_SECONDS)
   self.s.lifts = (self.s.lifts or 0) + 1
   self:saveDeadline()
end

-- The work is done: the curtain goes and the end with it, so it does not come back.
function obj:finish()
   local d, lifts = self.s.deadline, self.s.lifts or 0
   -- How many lifts came before: done after one means the last estimate held.
   self:log("done", d and (self:clock(d) .. " " .. L.past(os.time(), d)
      .. (lifts > 0 and (" 延長" .. lifts .. "回") or "")) or "")
   if self.s.shown then self:drainHeld() end
   self:hide()
   self:clearDeadline("done")
end

-- Keys still down at a lift (Esc held, the number key that answered last, Enter) are eaten until released.
function obj:drainHeld()
   self.draining = {}
   for code in pairs(self.keysDown or {}) do self.draining[code] = true end
   if self.drainTimer then self.drainTimer:stop(); self.drainTimer = nil end
   if next(self.draining) then
      self.drainTimer = hs.timer.doAfter(L.DRAIN_SECONDS, function() self:stopDrain() end)
   end
end

-- A curtain Esc cannot lift would lock the owner out, so it is not shown. It is tried again after
-- `after` seconds. The log line and the alert come once per reason, not on every retry, so a reason
-- that lasts (Secure Keyboard Entry left on) does not flood either.
local RETRY_SECONDS = 60
function obj:cannotShow(why, msg, after)
   self:hide()
   self.s.snooze_until = os.time() + (after or RETRY_SECONDS)
   self:saveDeadline()
   if why == self.notShownWhy then return end
   self.notShownWhy = why
   self:log("not-shown", why)
   hs.alert.show("幕を出せません: " .. msg, 6)
end

-- Rows under the clock, from its top: the end, then the choices (one line each).
local SUB_Y = 190
local HINT_Y = 245
local CHIP_R = 34
local RING_RADIUS = 48
local RING_WIDTH = 8
function obj:show(redraw)
   local s = self.s
   self:dropHint()
   -- Under Secure Input the key tap sees nothing, so Esc would never reach it.
   if hs.eventtap.isSecureInputEnabled() then
      return self:cannotShow("secure input", "パスワード入力中などでキーを読めません（解ければ出ます）")
   end
   self.escTap:start()
   if not self.escTap:isEnabled() then
      return self:cannotShow("tap off", "Hammerspoon にアクセシビリティの許可が要ります", L.SNOOZE_SECONDS)
   end
   s.shown = true
   if not redraw then
      self.keysDown, self.escSpent, self.typed = {}, nil, 0
      self.shownAt = hs.timer.absoluteTime() / 1e9
      self.idleAtShow = hs.host.idleTime()
   end
   -- A half-built curtain (an error on the second screen, or no screen at all just after wake)
   -- would swallow keys over a screen that is not covered.
   local ok, err = pcall(function()
      for _, screen in ipairs(hs.screen.allScreens()) do
         local f = screen:fullFrame()
         local c = hs.canvas.new(f)
         c:level(hs.canvas.windowLevels.screenSaver)
         c:behavior({ "canJoinAllSpaces", "stationary" })
         -- Swallow clicks so the apps underneath cannot be used through the curtain.
         c:canvasMouseEvents(true, true)
         c:mouseCallback(function() end)
         c:clickActivating(false)
         c[1] = { type = "rectangle", action = "fill",
                  fillColor = { red = 0.05, green = 0.05, blue = 0.08, alpha = 0.96 } }
         local top = f.h * 0.30
         c[2] = {
            type = "text", text = self:clock(os.time()),
            textSize = 120, textColor = { white = 0.95 }, textAlignment = "center",
            frame = { x = 0, y = top, w = f.w, h = 180 },
         }
         c[3] = {
            type = "text", text = self:hint(),
            textSize = 26, textColor = { white = 0.75 }, textAlignment = "center",
            frame = { x = 0, y = top + HINT_Y, w = f.w, h = 40 },
         }
         -- The hold ring: a dim track and the arc left on it, hidden until Esc is held (setRing).
         local chipY = top + HINT_Y + 50 + CHIP_R
         local ring = { x = f.w / 2, y = chipY + CHIP_R + 30 + RING_RADIUS }
         c[4] = { type = "circle", action = "stroke", center = ring, radius = RING_RADIUS,
                  strokeWidth = RING_WIDTH, strokeColor = HIDDEN }
         c[5] = { type = "arc", action = "stroke", arcRadii = false, center = ring, radius = RING_RADIUS,
                  startAngle = 0, endAngle = 359.9, strokeWidth = RING_WIDTH, strokeColor = HIDDEN }
         c[6] = {
            type = "text", text = self:subLine(),
            textSize = 28, textColor = { white = 0.75 }, textAlignment = "center",
            frame = { x = 0, y = top + SUB_Y, w = f.w, h = 45 },
         }
         -- Small and dim at the bottom, so the way out is not forgotten on a machine that rarely needs it.
         c[7] = {
            type = "text", text = "非常口: " .. L.EMERGENCY_WORD .. " と打つ（記録に残ります）",
            textSize = 14, textColor = { white = 0.35 }, textAlignment = "center",
            frame = { x = 0, y = f.h - 60, w = f.w, h = 24 },
         }
         -- The choices as chips: a coloured circle with the number key, and the minutes in it.
         local n = #L.EXTENDS
         local gap = CHIP_R * 2 + 36
         for i, e in ipairs(L.EXTENDS) do
            local cx = f.w / 2 + (i - (n + 1) / 2) * gap
            c[7 + 2 * i - 1] = { type = "circle", action = "fill", fillColor = HIDDEN,
                                 center = { x = cx, y = chipY }, radius = CHIP_R }
            c[7 + 2 * i] = { type = "text", text = i .. "\n" .. e.minutes .. "分", textSize = 22,
                             textColor = HIDDEN, textAlignment = "center",
                             frame = { x = cx - CHIP_R, y = chipY - CHIP_R + 4, w = CHIP_R * 2, h = CHIP_R * 2 } }
         end
         -- What the owner said they were doing, above the clock: the way back to it when the curtain lifts.
         local note = not self.previewing and self:taskNote() or (self.previewing and "資料を作る（試し）") or nil
         if note then
            c[7 + 2 * #L.EXTENDS + 1] = {
               type = "text", text = "やること: " .. L.clip_note(note), textSize = 30,
               textColor = { white = 0.85 }, textAlignment = "center",
               frame = { x = 0, y = top - 60, w = f.w, h = 44 },
            }
         end
         c:show()
         table.insert(self.canvases, c)
      end
   end)
   if not ok or #self.canvases == 0 then
      -- A screen just plugged in or woken is often ready by the next tick, so retry soon.
      return self:cannotShow(ok and "no screen" or ("canvas: " .. tostring(err)), "画面を覆えませんでした", 15)
   end
   self.notShownWhy = nil
   self.tintKey, self.chipsOn = nil, false
   -- Every second, so the clock turns over on the minute rather than up to a tick late.
   if not self.clockTimer then self.clockTimer = hs.timer.doEvery(1, function() self:refreshClock() end) end
   if not redraw and not self.previewing then self:log("show", s.deadline and self:clock(s.deadline) or "") end
end

-- A trial of the curtain as it looks now, for trying a design without waiting for an end: a made-up end
-- `late` minutes ago, after `lifts` lifts. Any key ends it (a screenshot shortcut excepted), and so does
-- the timeout. It changes no state, writes nothing and logs nothing: the real state is put back as it was.
local PREVIEW_SECONDS = 10
function obj:endPreview()
   if not self.previewing then return end
   if self.previewTimer then self.previewTimer:stop(); self.previewTimer = nil end
   self:hide()
   self.s, self.realS, self.previewing = self.realS, nil, nil
end

function obj:preview(late, lifts, from)
   if self.s.shown or self.previewing or self.draining then return end
   self.realS = self.s
   self.s = { deadline = os.time() - late * 60, shown = false, lifts = lifts or 0, from = from }
   self.previewing = true
   self:show()
   if not self.s.shown then self:endPreview(); return end
   self.previewTimer = hs.timer.doAfter(PREVIEW_SECONDS, function() self:endPreview() end)
end

-- While the curtain is up every key and scroll is swallowed, so nothing is typed or closed blind
-- underneath. Esc held: a key down starts the count, a key up before it ends cancels it. After the
-- lift it eats the keys still held, until each is released or L.DRAIN_SECONDS.
function obj:makeEscTap()
   local T = hs.eventtap.event.types
   return hs.eventtap.new({ T.keyDown, T.keyUp, T.flagsChanged, T.scrollWheel }, function(e)
      if self.previewing then
         local code, isDown = e:getKeyCode(), e:getType() == T.keyDown
         if not isDown and self.passing[code] then self.passing[code] = nil; return false end
         if isDown and L.is_screenshot_key(hs.keycodes.map[code], e:getFlags()) then
            self.passing[code] = true; return false
         end
         -- Ended after this callback returns: the keys still down are eaten, so none reaches the app below.
         if isDown then hs.timer.doAfter(0, function() self:endPreview() end) end
         return true
      end
      if not self.s.shown then
         local code = e:getKeyCode()
         local act = L.tap_action(false, self.drainTimer ~= nil, (self.draining or {})[code] == true,
            e:getType() == T.keyUp)
         if act == "swallow_stop" then
            self.draining[code] = nil
            if not next(self.draining) then self:stopDrain() end
         end
         return act ~= "pass"
      end
      if e:getType() == T.scrollWheel or e:getType() == T.flagsChanged then return true end
      local code, isDown = e:getKeyCode(), e:getType() == T.keyDown
      -- The system's screenshot keys reach the system (a picture of the curtain is a fair thing to want);
      -- the release of a key let through goes too, or the system would see it held.
      if not isDown and self.passing[code] then self.passing[code] = nil; return false end
      if isDown and L.is_screenshot_key(hs.keycodes.map[code], e:getFlags()) then
         self.passing[code] = true; return false
      end
      -- Every key held under the curtain, so a lift can eat the releases still to come.
      self.keysDown[code] = isDown or nil
      if isDown and code ~= ESC then
         self.typed = L.emergency_step(self.typed or 0, hs.keycodes.map[code])
         if self.typed == #L.EMERGENCY_WORD then self:lift(nil, L.EMERGENCY); return true end
      end
      if code ~= ESC then
         local isRepeat = e:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0
         -- Only a fresh press: Enter held from the app underneath when the curtain came up repeats.
         local shownFor = hs.timer.absoluteTime() / 1e9 - (self.shownAt or 0)
         local ready = L.keys_ready(shownFor, self.idleAtShow)
         if isDown and not isRepeat and not ready then
            local name = (ENTER[code] and L.can_finish(self.s.from) and "Enter")
               or (DIGITS[code] and (self.asking or self:quick()) and "数字キー")
            if name then self:tooSoon(shownFor, name) end
         end
         if isDown and not isRepeat and ENTER[code] and L.can_finish(self.s.from) and ready
            and L.is_answer(e:getFlags()) then
            self:finish(); return true
         end
         -- Only a fresh press: a number key held from the app underneath repeats.
         local ext = isDown and not isRepeat and L.is_answer(e:getFlags())
            and DIGITS[code] and L.extend_of(DIGITS[code])
         if ext and (self.asking or (ready and self:quick())) then self:lift(ext) end
         return true
      end
      if not isDown then
         self.escSpent = nil
         self:stopHold()
         self:setText(self:hint())
         return true
      end
      if not L.starts_hold(self.holdTimer ~= nil, self.escSpent) then return true end
      -- Redrawn about 30 times a second so the ring empties smoothly rather than in 5 steps.
      -- A monotonic clock, so a clock change while Esc is held neither shortens nor stretches the hold.
      local function seconds() return hs.timer.absoluteTime() / 1e9 end
      local pressed = seconds()
      local function redraw()
         local share, left = L.hold_left(seconds() - pressed, L.hold_seconds(self.s.lifts))
         if share <= 0 then
            if L.after_hold(self.asking ~= nil) == "lift" then self:lift(); return end
            -- The questions come up and the hold ends there: holding on does nothing, so skipping
            -- them takes a release and a second press, never the same press held a little long.
            self.escSpent = true
            self:stopHold()
            self:ask()
            return
         end
         self:setRing(share)
         self:setText(self.asking and ("選ばずに上げるまで あと " .. left .. " 秒") or ("あと " .. left .. " 秒"))
      end
      self.holdTimer = hs.timer.doEvery(1 / 30, redraw)
      redraw()
      return true
   end)
end

-- The menu bar icon: a drawn curtain (a rod and two drapes with pleats), a template image so macOS
-- tints it for light and dark bars. Where drawing fails the title keeps the hourglass it had before.
local function curtainIcon(ink, template)
   local ok, img = pcall(function()
      local c = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
      c[1] = { type = "rectangle", action = "fill", fillColor = ink, frame = { x = 1, y = 2, w = 16, h = 2 } }
      -- Drapes hanging from the rod, each wider at the hem, with a gap between them.
      c[2] = { type = "segments", action = "fill", fillColor = ink, closed = true, coordinates = {
         { x = 2, y = 4 }, { x = 8.4, y = 4 }, { x = 8.4, y = 12 }, { x = 6.4, y = 16 }, { x = 1.2, y = 16 } } }
      c[3] = { type = "segments", action = "fill", fillColor = ink, closed = true, coordinates = {
         { x = 9.6, y = 4 }, { x = 16, y = 4 }, { x = 16.8, y = 16 }, { x = 11.6, y = 16 }, { x = 9.6, y = 12 } } }
      -- Pleats cut out of the drapes.
      for i, x in ipairs({ 4, 6.2, 12, 14.2 }) do
         c[3 + i] = { type = "segments", action = "stroke", strokeColor = { white = 1 - (ink.white or 0) },
                      strokeWidth = 0.8,
                      compositeRule = "clear", coordinates = { { x = x, y = 5 }, { x = x, y = 15.5 } } }
      end
      local i = c:imageFromCanvas()
      c:delete()
      i:template(template)
      return i
   end)
   return ok and img or nil
end

function obj:refreshMenu()
   if not self.menu then return end
   local s, now = self.s, os.time()
   -- Paused, unless a sooner end is near or has come: that one is what the owner needs to see.
   if s.paused and not (s.deadline and s.deadline - now <= NEAR_SECONDS) then
      self.menu:setTitle("⏸ あと" .. L.left(0, s.paused)
         .. (s.deadline and ("・" .. self:clock(s.deadline) .. "に幕") or ""))
   elseif not s.deadline then
      self.menu:setTitle(self.menuMark)
   elseif s.deadline > now then
      -- The bar shows the share left since the end was set; the text, minutes or the time.
      local start = self:isPolled(s.from or "") and s.deadline - AUTO_BAR_SECONDS or s.set_at
      local bar = L.bar(now, start, s.deadline, BAR_CELLS)
      local text = s.deadline - now <= COUNTDOWN_SECONDS and ("あと " .. L.countdown(now, s.deadline))
         or (self:clock(s.deadline) .. "まで")
      self.menu:setTitle(self.menuMark .. (bar and (bar .. " ") or " ") .. text)
   elseif s.snooze_until and s.snooze_until > now then
      self.menu:setTitle(self.menuMark .. " " .. self:clock(s.snooze_until) .. "にまた幕")
   else
      self.menu:setTitle(self.menuMark .. " " .. self:clock(s.deadline) .. "過ぎ")
   end
end

-- How long the flash at the first mark stays: long enough to see, short enough not to cover a click.
local HINT_SECONDS = 4
local METER_W, METER_H = 110, 16
local METER_TEXT_W = 46
-- The curtain mark at the meter's left: it says where the bar comes from.
local METER_MARK_W = 22
-- How the meter is shown: "marks" (a flash at two minutes, then it stays for the last minute) or "always".
-- Kept in a file so a reload keeps the owner's choice.
function obj:pointerMode()
   if not self.pointerModeCache then
      local f = io.open(path(self, "pointer-mode"), "r")
      local m = f and f:read("*l") or nil
      if f then f:close() end
      self.pointerModeCache = (m == "always") and "always" or "marks"
   end
   return self.pointerModeCache
end

function obj:setPointerMode(m)
   self.pointerModeCache = m
   self:ensureState()
   local f = io.open(path(self, "pointer-mode"), "w")
   if f then f:write(m .. "\n"); f:close() end
end

-- What the owner said they are doing (typed after the time in the picker), kept with the end it was
-- written for: one file, "<end>\t<note>". Once the end changes or goes, the note is no longer read, so it
-- cannot outlive its task.
function obj:saveTask(deadline, note)
   self:ensureState()
   self.taskCache = { deadline = deadline, note = note ~= "" and note or nil }
   if note == "" then os.remove(path(self, "task")); return end
   local f = io.open(path(self, "task"), "w")
   if f then f:write(tostring(deadline) .. "\t" .. note .. "\n"); f:close() end
   self:log("task", note)
end

function obj:taskNote()
   local d = self.s.deadline
   if not d then return nil end
   -- Read from the file once per end, not twice a second: the meter asks on every tick.
   local cached = self.taskCache
   if cached and cached.deadline == d then return cached.note end
   local note = self:readTask(d)
   self.taskCache = { deadline = d, note = note }
   return note
end

function obj:readTask(d)
   local f = io.open(path(self, "task"), "r")
   local line = f and f:read("*l") or nil
   if f then f:close() end
   local at, note = (line or ""):match("^(%d+)\t(.+)$")
   return (tonumber(at) == d) and note or nil
end

-- The memory helps, each one switched on or off from the menu and kept across reloads: "switch" (a flash
-- of the note when another app comes forward) and "return" (the note again after being away).
local FLAG_DEFAULTS = { switch = true, ["return"] = true }
function obj:flag(name)
   local f = io.open(path(self, "flag-" .. name), "r")
   local v = f and f:read("*l") or nil
   if f then f:close() end
   if v == nil then return FLAG_DEFAULTS[name] end
   return v == "on"
end

function obj:setFlag(name, on)
   self:ensureState()
   local f = io.open(path(self, "flag-" .. name), "w")
   if f then f:write(on and "on\n" or "off\n"); f:close() end
end

-- Time left as a bar beside the mouse pointer, where the eyes already are (a bar, not a number: read at
-- a glance), with the note above it when there is one. No mouse callback, so clicks pass through.
-- `left` is seconds; the follow timer keeps it at the pointer.
function obj:drawMeter(left, note)
   if self.hintCanvas and self.hintNote ~= note then self:dropHint(0) end
   if not self.hintCanvas then
      local w, h = (note and 230 or METER_W) + METER_TEXT_W + METER_MARK_W, note and (METER_H + 24) or METER_H
      local c = hs.canvas.new({ x = 0, y = 0, w = w, h = h })
      c:level(hs.canvas.windowLevels.overlay)
      c:behavior({ "canJoinAllSpaces", "stationary" })
      c[1] = { type = "rectangle", action = "fill", fillColor = { white = 0, alpha = 0.7 },
         roundedRectRadii = { xRadius = 8, yRadius = 8 } }
      c[2] = { type = "rectangle", action = "fill", fillColor = { white = 1 },
         frame = { x = 3 + METER_MARK_W, y = h - METER_H + 3, h = METER_H - 6,
                   w = w - 6 - METER_TEXT_W - METER_MARK_W },
         roundedRectRadii = { xRadius = 5, yRadius = 5 } }
      local mark = self:meterMark()
      if mark then
         c[3] = { type = "image", image = mark, imageScaling = "scaleProportionally",
                  frame = { x = 4, y = h - METER_H, w = METER_H, h = METER_H } }
      else
         c[3] = { type = "text", text = "", textSize = 1, textColor = { alpha = 0 },
                  frame = { x = 0, y = 0, w = 1, h = 1 } }
      end
      -- The seconds left, to the right of the bar.
      c[4] = { type = "text", text = "", textSize = 13, textColor = { white = 1 }, textAlignment = "right",
               frame = { x = w - METER_TEXT_W - 2, y = h - METER_H, w = METER_TEXT_W, h = METER_H } }
      if note then
         c[5] = { type = "text", text = L.clip_note(note), textSize = 15, textColor = { white = 1 },
                  textAlignment = "center", frame = { x = 4, y = 3, w = w - 8, h = 22 } }
      end
      self.hintCanvas, self.hintNote, self.hintSize, self.meterAt = c, note, { w = w, h = h }, nil
      self:placeMeter()
      c:show(0.2)
      self.followStat = L.follow_new()
      self.hintFollow = hs.timer.doEvery(L.METER_FOLLOW_SECONDS, function() self:placeMeter() end)
   end
   local sz = self.hintSize
   local barW = sz.w - 6 - METER_TEXT_W - METER_MARK_W
   local px = math.floor(barW * L.meter_share(left))
   local tier = left <= 60 and 3 or left <= 120 and 2 or 1
   local secs = math.floor(left)
   if self.meterDrawn and self.meterDrawn.px == px and self.meterDrawn.tier == tier
      and self.meterDrawn.secs == secs then return end
   self.meterDrawn = { px = px, tier = tier, secs = secs }
   self.hintCanvas[4].text = L.countdown(0, secs)
   self.hintCanvas[2].frame = { x = 3 + METER_MARK_W, y = sz.h - METER_H + 3,
                                w = math.max(1, barW * L.meter_share(left)),
                                h = METER_H - 6 }
   self.hintCanvas[2].fillColor = L.meter_color(left)
end

-- The white drawn curtain, made once.
function obj:meterMark()
   if self.markImage == nil then self.markImage = curtainIcon({ white = 1 }, false) or false end
   return self.markImage or nil
end

function obj:placeMeter()
   if not self.hintCanvas then return end
   local p = hs.mouse.absolutePosition()
   -- Only when the pointer moved: a window move is a redraw too.
   if self.meterAt and self.meterAt.x == p.x and self.meterAt.y == p.y then return end
   self.meterAt = { x = p.x, y = p.y }
   if self.followStat then L.follow_add(self.followStat, hs.timer.secondsSinceEpoch()) end
   local scr = hs.mouse.getCurrentScreen() or hs.screen.mainScreen()
   local f, sz = scr:fullFrame(), self.hintSize
   self.hintCanvas:topLeft({ x = math.min(p.x + 18, f.x + f.w - sz.w), y = math.min(p.y + 18, f.y + f.h - sz.h) })
end

-- The note alone, large, for a moment: where the working memory tends to drop it. Nothing while the
-- curtain is up, and not again within FLASH_GAP_SECONDS, so switching apps all day is not a strobe.
local FLASH_GAP_SECONDS = 30
function obj:flashNote(text, seconds)
   if self.s.shown or self.previewing or self.noteCanvas then return end
   local now = os.time()
   if self.lastFlash and now - self.lastFlash < FLASH_GAP_SECONDS then return end
   self.lastFlash = now
   local f = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame()
   local w, h = math.min(f.w * 0.6, 760), 70
   local c = hs.canvas.new({ x = f.x + (f.w - w) / 2, y = f.y + 40, w = w, h = h })
   c:level(hs.canvas.windowLevels.overlay)
   c:behavior({ "canJoinAllSpaces", "stationary" })
   c[1] = { type = "rectangle", action = "fill", fillColor = { white = 0, alpha = 0.78 },
      roundedRectRadii = { xRadius = 12, yRadius = 12 } }
   c[2] = { type = "text", text = text, textSize = 26, textColor = { white = 1 }, textAlignment = "center",
            frame = { x = 12, y = 16, w = w - 24, h = h - 20 } }
   c:show(0.15)
   self.noteCanvas = c
   hs.timer.doAfter(seconds, function()
      if self.noteCanvas == c then self.noteCanvas = nil end
      c:delete(0.3)
   end)
end

-- Called twice a second. Back after being away (the longest idle spell ended): the note again, as
-- "さっきやってたこと". The idle time here is the owner's, not the machine's.
local AWAY_SECONDS = 5 * 60
function obj:memoryStep()
   local idle = hs.host.idleTime()
   local away = self.longestIdle or 0
   if idle < 2 and away >= AWAY_SECONDS then
      local note = self:taskNote()
      if note and self:flag("return") then self:flashNote("さっきやってたこと: " .. L.clip_note(note), 6) end
      self.longestIdle = 0
   elseif idle > away then
      self.longestIdle = idle
   elseif idle < 2 then
      self.longestIdle = 0
   end
end

function obj:startAppWatcher()
   if self.appWatcher then return end
   self.appWatcher = hs.application.watcher.new(function(_, event)
      if event ~= hs.application.watcher.activated then return end
      local note = self:taskNote()
      if note and self:flag("switch") then self:flashNote("やること: " .. L.clip_note(note), 3) end
   end)
   self.appWatcher:start()
end

-- Each half second: show, update or drop the meter for the end.
function obj:pointerHint(now, deadline)
   local s = self.s
   if self.pointerPreview then return end
   local left = deadline - now
   if s.shown or s.paused then self:dropHint(); return end
   if not self.hintMarks or self.hintMarks.deadline ~= deadline then self.hintMarks = { deadline = deadline } end
   -- A polled end was set whenever the poll got to it, so its set_at says nothing about the span.
   local span = (s.set_at and not self:isPolled(s.from or "")) and (deadline - s.set_at) or nil
   local mark = X.share_due(left, span, self.hintMarks, L.HINT_LATE_SECONDS, self.shareMarks)
      or L.hint_due(left, self.hintMarks)
   if mark and self:pointerMode() == "marks" and mark > L.POINTER_LAST_SECONDS then
      self.hintMarks[mark] = true
      self.flashUntil = now + HINT_SECONDS
      self:log("hint", tostring(mark))
   end
   local note = self:taskNote()
   if L.pointer_visible(self:pointerMode(), left, self.flashUntil ~= nil and now < self.flashUntil) then
      self:drawMeter(left, note)
   else
      self:dropHint()
   end
end

function obj:dropHint(fade)
   -- Logged once per meter, so the flicker can be measured instead of judged by eye.
   local line = self.followStat and L.follow_line(self.followStat)
   self.followStat = nil
   if line then self:log("follow", line) end
   if self.hintFollow then self.hintFollow:stop(); self.hintFollow = nil end
   if self.hintCanvas then self.hintCanvas:delete(fade or 0.3); self.hintCanvas = nil; self.hintNote = nil
      self.meterDrawn = nil end
end

-- A trial of the meter: from left0 seconds, draining rate times faster than real time (0 holds still).
local PREVIEW_HOLD_SECONDS = 8
local TRIAL_NOTE = "資料を作る（試し）"
function obj:previewMeter(left0, rate, note)
   if self.pointerPreview or self.s.shown then return end
   self.pointerPreview = true
   local t0 = hs.timer.absoluteTime() / 1e9
   self.pointerTimer = hs.timer.doEvery(0.1, function()
      local elapsed = hs.timer.absoluteTime() / 1e9 - t0
      local left = left0 - elapsed * rate
      -- rate 0 holds one moment still, for PREVIEW_HOLD_SECONDS.
      if left <= 0 or (rate == 0 and elapsed > PREVIEW_HOLD_SECONDS) then
         self.pointerTimer:stop(); self.pointerTimer = nil
         self.pointerPreview = nil
         self:dropHint()
         return
      end
      self:drawMeter(left, note)
   end)
end

function obj:dropPause(why)
   local s = self.s
   if not s.paused then return end
   s.paused, s.paused_at, s.paused_total = nil, nil, nil
   self:savePaused(); self:log("pause-dropped", why)
   self:refreshMenu()
end

-- For extensions: set (t, an epoch) or remove (nil) the end time. from: nil for an end the owner
-- or a remote request chose, or the name of an automatic source. why: for the log only.
function obj:setDeadline(t, from, why)
   local s = self.s
   -- A chosen time replaces a pause; an automatic end does not.
   if t and s.paused and not L.auto_from(from) then self:dropPause("chosen") end
   if t ~= s.deadline or from ~= s.from then
      local d = {}
      if t then d[#d + 1] = self:clock(t); d[#d + 1] = from or "chosen" end
      if why then d[#d + 1] = why end
      self:log(t and "set" or "clear", table.concat(d, " "))
      s.set_at = t and os.time() or nil
      -- A new end starts the count of lifts again.
      if t ~= s.deadline then s.lifts = nil end
      -- Only a new end ends a snooze, so setting the same end again does not bring the curtain straight back.
      s.snooze_until = nil
      -- A new end gets its own alert if it cannot be shown either.
      self.notShownWhy = nil
   end
   s.deadline, s.from = t, from
   self:saveDeadline()
   -- An end that ran out is not a decision: it must not make a newer request look stale.
   if not L.auto_from(from) and why ~= "expired" then
      self:ensureState()
      local f = io.open(path(self, "changed"), "w")
      if f then f:write(os.date("!%Y-%m-%dT%H:%M:%S") .. "\n"); f:close() end
   end
   self:refreshMenu()
end

-- For extensions: when the end time last changed by choice (UTC, "YYYY-MM-DDTHH:MM:SS"), or "".
-- A request from elsewhere older than this is stale: the owner has decided since.
function obj:lastChange() return readLine(path(self, "changed")) or "" end

-- For extensions: whether from is a polled source. Daily always is, even if polled is replaced by a
-- table without it.
function obj:isPolled(from) return from == "daily" or (self.polled or {})[from] == true end

-- For extensions: the end of this polled source that was removed by hand, or nil.
function obj:skipOf(from)
   if not self:isPolled(from or "") then return nil end
   return tonumber(readLine(path(self, from .. "-skip")) or "")
end

-- For extensions: remove the end time on purpose. A polled end is remembered as skipped,
-- so the next poll does not set the same one again.
function obj:clearDeadline(why)
   local s = self.s
   if why ~= "paused" then self:dropPause(why or "manual") end
   if self:isPolled(s.from or "") and s.deadline then
      self:ensureState()
      local f = io.open(path(self, s.from .. "-skip"), "w")
      if f then f:write(tostring(s.deadline) .. "\n"); f:close() end
   end
   self:setDeadline(nil, nil, why or "manual")
end

-- For extensions: the state (deadline, snooze_until, shown, from, paused, set_at). Read it; change it
-- only through setDeadline and clearDeadline.
function obj:state() return self.s end

-- For extensions: true while the curtain is up or the held Esc is still being eaten, when a reload
-- would drop the key tap halfway.
function obj:busy() return self.s.shown or self.drainTimer ~= nil end

function obj:dailyEnd(now)
   local f = io.open(path(self, "daily-end"), "r")
   local conf = self.dailyDefault
   if f then conf = f:read("*a"); f:close() end
   if not conf then return nil end
   return L.daily_ends(now, self.tz, conf, self:skipOf("daily"))
end

function obj:checkDaily(now)
   local s = self.s
   if s.deadline and (not self:isPolled(s.from or "") or now >= s.deadline) then return end
   -- Only an earlier end replaces the one set: daily_end drops an end in its last minute, so recomputing
   -- from nothing would lose tonight's curtain.
   local d = self:dailyEnd(now)
   if d and (not s.deadline or d < s.deadline) then self:setDeadline(d, "daily") end
end

function obj:step()
   if self.previewing then return end
   local s, now = self.s, os.time()
   self:refreshOffset()
   -- Secure Input turned on under a curtain already up: Esc can no longer reach the tap.
   if s.shown and hs.eventtap.isSecureInputEnabled() then
      self:cannotShow("secure input", "パスワード入力中などでキーを読めません（解ければ出ます）")
   end
   if s.paused and now - s.paused_at >= L.STALE_SECONDS then self:dropPause("stale") end
   self:refreshMenu()
   if self.onStep then self.onStep(now) end
   self:checkOpen(now)
   self:checkDaily(now)
   local a = L.decide(s, os.time(), hs.host.idleTime())
   if a == "show" then self:show()
   elseif a == "hide" then self:log("hide", "end moved or removed"); self:hide()
   elseif a == "clear" then self:hide(); self:setDeadline(nil, s.from, "expired") end
   self:focusStep()
   local attr = hs.fs.attributes(self:logFile())
   if attr and attr.size > LOG_TRIM_BYTES then self:trimLog() end
end

-- Focus. Below the curtain (floating, not screenSaver), and frame() rather than fullFrame(): the menu
-- bar and the Dock stay lit, so the clock and the way to switch stay in sight.
local FOCUS_LEVEL = hs.canvas.windowLevels.floating
-- A window moved or another app's window came forward shows within this many seconds.
local FOCUS_REDRAW_SECONDS = 0.5
local FOCUS_MODS, FOCUS_LETTER, FOCUS_KEY = { "ctrl", "alt", "cmd" }, "f", "⌃⌥⌘F"
-- The picker on two keys, Caps Lock and T: Caps Lock is the Hyper key (⌃⌥⇧⌘) on this Mac
-- (KEYBINDINGS.md), so the end is set without the mouse.
local TIME_MODS, TIME_LETTER, TIME_KEY = { "ctrl", "alt", "shift", "cmd" }, "t", "Caps Lock+T"
-- hammerspoon/nudge.lua shows these keys after a menu click until they are a habit. Optional, so the
-- Spoon still runs on its own.
local nudgeOk, nudge = pcall(require, "nudge")
if not nudgeOk then nudge = nil end
local NUDGE_TIME, NUDGE_FOCUS, NUDGE_DONE = "curtain.time", "curtain.focus", "curtain.done"
-- Done before the curtain comes, so an end that held is counted then, not only at the next curtain.
local DONE_MODS, DONE_LETTER, DONE_KEY = { "ctrl", "alt", "shift", "cmd" }, "return", "Caps Lock+Enter"

-- Use with no end declared (openAfter): the count survives a reload through stateDir/open-since.
function obj:saveOpen(now)
   if not self.openSince then
      if self.openSaved ~= 0 then os.remove(path(self, "open-since")); self.openSaved = 0 end
      return
   end
   if now - self.openSaved < 60 then return end
   self:ensureState()
   local f = io.open(path(self, "open-since"), "w")
   if f then f:write(self.openSince .. " " .. now .. "\n"); f:close(); self.openSaved = now end
end

function obj:checkOpen(now)
   if not self.openAfter then return end
   local s, before, stop = self.s, self.openSince, nil
   -- A gap in the ticks is a Mac that slept, which leaves the idle time near 0 on waking: start again.
   -- A paused end is a decision too, kept for later.
   if s.paused or (self.openSeen and now - self.openSeen >= X.OPEN_IDLE) then self.openSince = nil end
   self.openSeen = now
   if s.paused then self:saveOpen(now); return end
   self.openSince, stop = X.open_step(self.openSince, s.deadline, s.from, now, hs.host.idleTime(), self:busy(),
                                      self.openAfter)
   if self.openSince ~= before then self.openSaved = self.openSince and 0 or self.openSaved end
   self:saveOpen(now)
   if not stop then return end
   self:setDeadline(stop, "open")
   if not self.onOpen then
      hs.alert.show("終わりを決めずに続けています。" .. self:clock(stop) .. " に幕（" .. TIME_KEY .. " で決め直す）", 4)
      return
   end
   local ok, err = pcall(self.onOpen, stop)
   if not ok then print("Curtain onOpen: " .. tostring(err)) end
end

-- peekKey: the meter beside the pointer for a moment, as at its marks. Logged, so it can be seen
-- whether the key is used.
local PEEK_SECONDS = 4
function obj:peek()
   local s = self.s
   if s.shown or (s.deadline and s.deadline <= os.time()) then hs.alert.show("幕の時刻を過ぎています", 2); return end
   if s.paused then hs.alert.show("一時停止中（残り " .. L.left(0, s.paused) .. "）", 2); return end
   if not s.deadline then hs.alert.show("終わりは決まっていません（" .. TIME_KEY .. " で決める）", 2); return end
   self.flashUntil = os.time() + PEEK_SECONDS
   self:log("peek", self:clock(s.deadline))
end

function obj:focusCuts()
   local wins = {}
   -- orderedWindows: front to back, so a window over the kept one can be darkened again.
   for _, w in ipairs(hs.window.orderedWindows()) do
      local app = w:application()
      if app and w:isStandard() then
         wins[#wins + 1] = { kept = self.focusing.apps[app:name()] == true, frame = w:frame() }
      end
   end
   return L.focus_cuts(wins)
end

function obj:focusDraw()
   local f = self.focusing
   local cuts = self:focusCuts()
   local screens = hs.screen.allScreens()
   -- Screens are in the key too, so a display plugged in during focus is dimmed straight away.
   local k = {}
   for _, scr in ipairs(screens) do
      local r = scr:frame()
      k[#k + 1] = "s" .. r.x .. "," .. r.y .. "," .. r.w .. "," .. r.h
   end
   for _, cut in ipairs(cuts) do
      local r = cut.frame
      k[#k + 1] = (cut.clear and "c" or "d") .. r.x .. "," .. r.y .. "," .. r.w .. "," .. r.h
   end
   k = table.concat(k, ";")
   if k == f.last then return end
   f.last = k
   for _, c in ipairs(f.canvases) do c:delete() end
   f.canvases = {}
   local dark = { red = 0, green = 0, blue = 0.02, alpha = self.focusDim }
   for _, scr in ipairs(screens) do
      local sf = scr:frame()
      local c = hs.canvas.new(sf)
      c:level(FOCUS_LEVEL)
      c:behavior({ "canJoinAllSpaces", "stationary" })
      c[1] = { type = "rectangle", action = "fill", fillColor = dark }
      -- "clear" erases what is under it in this canvas; a later dark fill puts it back.
      for _, cut in ipairs(cuts) do
         local o = L.clip_local(cut.frame, sf)
         if o and cut.clear then
            c[#c + 1] = { type = "rectangle", action = "fill", compositeRule = "clear",
                          fillColor = { white = 0 }, frame = o }
         elseif o then
            c[#c + 1] = { type = "rectangle", action = "fill", fillColor = dark, frame = o }
         end
      end
      c:show()
      f.canvases[#f.canvases + 1] = c
   end
end

--- Curtain:focus(apps, untilT)
--- Method
--- For extensions: dim every app but the ones named in apps (none: the app in front) until untilT,
--- which must be the end time set; it ends with that end, under the curtain, on ⌃⌥⌘F or stopFocus().
--- Returns true when it started.
function obj:focus(apps, untilT)
   untilT = untilT or self.s.deadline
   if not untilT or untilT <= os.time() or untilT ~= self.s.deadline or self.s.shown then return false end
   self:stopFocus("moved")
   local keep, n = {}, 0
   for _, name in ipairs(apps or {}) do
      if not keep[name] then keep[name] = true; n = n + 1 end
   end
   if n == 0 then
      local front = hs.application.frontmostApplication()
      if front then keep[front:name()] = true; n = 1 end
   end
   if n == 0 then return false end
   self.focusing = { apps = keep, untilT = untilT, canvases = {} }
   self:log("focus", tostring(n))
   hs.alert.show("集中: " .. self:clock(untilT) .. " まで、ほかのアプリを暗くします（" .. FOCUS_KEY .. " で解除）", 4)
   self:focusDraw()
   -- A draw that fails (a screen going away mid-draw) ends focus rather than failing every tick.
   self.focusTimer = hs.timer.doEvery(FOCUS_REDRAW_SECONDS, function()
      if self.focusing and not pcall(self.focusDraw, self) then self:stopFocus("moved") end
   end)
   self:refreshMenu()
   return true
end

--- Curtain:stopFocus(why)
--- Method
--- For extensions: end focus, if any; why goes to the log (logic.FOCUS_END lists the reasons).
function obj:stopFocus(why)
   local f = self.focusing
   if not f then return end
   self.focusing = nil
   if self.focusTimer then self.focusTimer:stop(); self.focusTimer = nil end
   for _, c in ipairs(f.canvases) do c:delete() end
   self:log("focus-end", why or "off")
   self:refreshMenu()
end

-- For extensions: true while focus dims the other apps.
function obj:isFocusing() return self.focusing ~= nil end

-- The focus key starts focus on the app in front, or ends it. Pressed in the app being worked in,
-- it needs no trip to the menu bar.
function obj:toggleFocus()
   if nudge then nudge.fast(NUDGE_FOCUS) end
   if self.focusing then
      self:stopFocus("owner"); hs.alert.show("集中の暗転を解除しました")
   elseif not self:focus({}) then
      local s = self.s
      hs.alert.show((s.shown and "幕が出ている間は集中できません")
         or ((not s.deadline or s.deadline <= os.time()) and "集中は終わりの時刻を決めてから（幕のメニュー）")
         or "前面のアプリが見つかりません")
   end
end

function obj:focusStep()
   if not self.focusing then return end
   local why = L.focus_should_end(self.focusing.untilT, self.s.deadline, self.s.shown, os.time())
   if why then self:stopFocus(why) end
end

-- A Spotlight-like picker: minutes from now first ("25" is 25 minutes), then times ("1230", "945");
-- arrows and Enter choose.
local NONE = { text = "当てはまる時刻がありません", subText = "例 25（分）・1230・12:30・945（続けてやること）" }

function obj:choicesFor(query)
   local now, out = os.time(), {}
   -- With nothing typed, the extension's one task comes first, so Enter alone decides what to do now.
   local top = query == "" and self.pickerTop and select(2, pcall(self.pickerTop)) or nil
   if type(top) == "table" and top.text and top.minutes then
      out[1] = { text = top.text, subText = top.subText, min = top.minutes, url = top.url, top = true }
   end
   local timeQuery, note = L.split_note(query)
   query = timeQuery
   local withNote = note ~= "" and ("　やること: " .. L.clip_note(note)) or ""
   for _, min in ipairs(L.minute_choices(query)) do
      out[#out + 1] = { text = "あと" .. L.left(0, min * 60) .. "（" .. self:clock(now + min * 60) .. "）",
                        subText = "今から" .. L.left(0, min * 60) .. withNote, min = min, note = note }
   end
   for _, t in ipairs(L.time_choices(now, self.tz, query)) do
      out[#out + 1] = { text = self:clock(t), subText = "あと" .. L.left(now, t) .. withNote, t = t, note = note }
   end
   if #out == 0 then out[1] = NONE end
   return out
end

function obj:makeChooser()
   local c = hs.chooser.new(function(choice)
      if not choice then return end
      if not (choice.t or choice.min) then hs.alert.show("終わりの時刻は決まっていません"); return end
      -- The curtain may have come up while the picker sat open; choosing then must not take it down.
      if self:keysBusy() then return end
      -- Minutes count from the choice, not from when the list was built.
      local t = choice.min and (os.time() + choice.min * 60) or choice.t
      -- The list was built when the query last changed; the picker may have sat open since.
      if t <= os.time() then hs.alert.show(self:clock(t) .. " はもう過ぎました"); return end
      self:setDeadline(t)
      self:saveTask(t, choice.note or "")
      hs.alert.show("終わり " .. self:clock(t) .. ((choice.note or "") ~= "" and ("　" .. L.clip_note(choice.note)) or ""))
      if choice.top then
         -- hs.chooser keeps only plain data in a choice, so the extension is asked again for its callback.
         local ok, top = pcall(self.pickerTop)
         if ok and type(top) == "table" and type(top.chosen) == "function" then pcall(top.chosen) end
         if choice.url then hs.urlevent.openURL(choice.url) end
      end
   end)
   c:placeholderText("あと何分（例 25）か終わりの時刻（例 1230）。続けて今からやること（例 25 資料を作る）")
   c:rows(8)
   c:queryChangedCallback(function(q) c:choices(self:choicesFor(q)) end)
   return c
end

function obj:askTime()
   self.chooser:query("")
   self.chooser:choices(self:choicesFor(""))
   self.chooser:show()
end

-- Hyper+T (Caps Lock+T) and the hammerspoon://curtain link (for a launcher such as Raycast) open the
-- picker. The link only opens it: the owner still types and chooses the time, and nothing in it is read.
function obj:askFromKeys()
   if nudge then nudge.fast(NUDGE_TIME) end
   if not self:keysBusy() then self:askTime() end
end

-- A menu click that the time key does too: set the end, and show the key while it is still new.
function obj:setFromMenu(t)
   self:setDeadline(t)
   self:nudgeKey(NUDGE_TIME, TIME_KEY)
end

-- The work is done before the curtain: logged as done, the end (or a paused one) removed, as Enter on
-- the curtain does. An end already past (the curtain lifted and due back) logs how far past.
function obj:doneEarly(fromKey)
   local s = self.s
   if s.shown then hs.alert.show("幕の上では Enter で終われます"); return end
   local finishDeadline = s.deadline and L.can_finish(s.from)
   if not (finishDeadline or s.paused) then
      hs.alert.show("自分で決めた終わりがありません"); return
   end
   if nudge and fromKey then nudge.fast(NUDGE_DONE) end
   if not fromKey then self:nudgeKey(NUDGE_DONE, DONE_KEY) end
   self:stopFocus("done")
   if finishDeadline then
      self:finish()
   else
      local lifts = (s.lifts and s.lifts > 0) and (" 延長" .. s.lifts .. "回") or ""
      self:log("done", "paused " .. L.left(0, s.paused) .. lifts)
      self:dropPause("done")
   end
   hs.alert.show("おつかれさまでした（終わりを消しました）")
end

function obj:nudgeKey(id, key)
   if nudge and nudge.slow(id, key) then self:log("nudge", id) end
end

-- While the curtain is up, a new end would take it down without the Esc hold. A snooze is not held
-- back: the menu's rows set an end then too, and the curtain still comes at the new end.
function obj:keysBusy()
   if self.s.shown then
      hs.alert.show("幕が出ている間は終わりの時刻を変えられません"); return true
   end
   return false
end

function obj:pick(t, note)
   return { title = self:clock(t) .. (note and ("（" .. note .. "）") or ""), checked = self.s.deadline == t,
            fn = function() self:setFromMenu(t) end }
end

-- Keys on the curtain, as KEYBINDINGS.md lists them.
local CURTAIN_KEYS = {
   { "続ける（1・2・3 = 5・10・15分、4 = 脇道5分）", "数字キー" },
   { "上げる", "Esc 長押し" },
   { "終わった（自分で決めた時刻だけ）", "Enter" },
   { "非常口", "exit と打つ" },
}
-- Room for the longest label before the key column; the menu is as wide as this tab stop.
local KEY_TAB = 300

-- A menu row with its key right-aligned, the way macOS shows a shortcut, and under it one small grey line
-- on what a press does (owner 2026-12-13: the menu did not say what its rows do). Hammerspoon cannot
-- attach a global hotkey to a menu row, so the key is drawn as text after a right tab stop.
function obj:keyItem(label, key, item, what)
   item = item or {}
   item.tooltip = what
   local head = key and (label .. "\t" .. key) or label
   if hs.styledtext then
      -- System colors and the menu font, so the row looks like the plain ones in light and dark mode.
      local font = hs.styledtext.defaultFonts and hs.styledtext.defaultFonts.menu or nil
      local style = { paragraphStyle = { tabStops = { { location = KEY_TAB, tabStopType = "right" } } },
                      color = { list = "System", name = item.disabled and "secondaryLabelColor" or "labelColor" },
                      font = font }
      item.title = hs.styledtext.new(head, style)
      if what then
         local small = font and { name = font.name, size = math.max((font.size or 14) - 3, 10) } or { size = 11 }
         item.title = item.title .. hs.styledtext.new("\n" .. what, {
            color = { list = "System", name = item.disabled and "tertiaryLabelColor" or "secondaryLabelColor" },
            font = small })
      end
   else
      item.title = (key and (label .. "　" .. key) or label) .. (what and ("\n" .. what) or "")
   end
   return item
end

local BUILTIN_LABELS = { daily = "・毎日の終わり", open = "・時間未定" }
function obj:menuItems()
   local s, now = self.s, os.time()
   local label = self.fromLabels[s.from or ""] or BUILTIN_LABELS[s.from or ""] or ""
   local m = {}
   if s.deadline then
      table.insert(m, self:keyItem("終わり " .. self:clock(s.deadline)
         .. (s.deadline > now and ("（あと" .. L.left(now, s.deadline) .. "）") or "") .. label, nil,
         { disabled = true }, "この時刻に黒い幕が下りて、画面が暗くなる"))
   else
      table.insert(m, self:keyItem("終わりの時刻は未設定", nil, { disabled = true },
         "下で時刻を決めると、その時刻に黒い幕が下りる"))
   end
   -- Pause keeps what is left; resume starts it again from now. The state is read again on click:
   -- a poll may have changed it while the menu was open.
   if s.paused and L.resume_plan(s, now, s.paused) ~= "wait" then
      table.insert(m, self:keyItem("▶ 再開（あと" .. L.left(0, s.paused) .. "）", nil, { fn = function()
         local now2, left = os.time(), s.paused
         if not left then return end
         local plan = L.resume_plan(s, now2, left)
         if plan == "wait" then return end
         local total = s.paused_total
         s.paused, s.paused_at, s.paused_total = nil, nil, nil; self:savePaused()
         self:log("resume", L.left(0, left))
         self:setDeadline(plan)
         -- The bar goes on from where it stopped, not full again.
         if total then s.set_at = plan - total; self:saveDeadline(); self:refreshMenu() end
      end }, "取っておいた残りの時間から、また数え始める"))
      table.insert(m, self:keyItem("⏸ を捨てる", nil, { fn = function() self:dropPause("manual") end },
         "取っておいた残りを消す（幕は出ない）"))
   elseif L.can_pause(s, now) then
      table.insert(m, self:keyItem("⏸ 一時停止", nil, { fn = function()
         if not L.can_pause(s, os.time()) then return end
         local left = s.deadline - os.time()
         s.paused, s.paused_at = left, os.time()
         s.paused_total = s.set_at and (s.deadline - s.set_at) or nil
         self:savePaused()
         self:log("pause", L.left(0, left))
         self:clearDeadline("paused")
      end }, "残りの時間を取っておき、幕を止める（▶ でまた続ける）"))
   end
   -- Choosing an end: the minutes and the times sit in submenus, so the top level stays short.
   table.insert(m, { title = "-" })
   local minutes = {}
   for _, min in ipairs(L.MINUTES) do
      table.insert(minutes, { title = L.left(0, min * 60),
                              fn = function() self:setFromMenu(os.time() + min * 60) end })
   end
   table.insert(m, { title = "あと何分で幕を下ろす", menu = minutes })
   local times = {}
   for _, t in ipairs(L.slots(now, self.tz, 6)) do table.insert(times, self:pick(t)) end
   for _, mk in ipairs(self.marks) do
      local t = L.parse_time(mk[1], now, self.tz)
      if t and t - now >= 10 * 60 and t - now < 14 * 3600 then table.insert(times, self:pick(t, mk[2])) end
   end
   table.insert(m, { title = "何時に幕を下ろす", menu = times })
   table.insert(m, self:keyItem("分か時刻を打つ…", TIME_KEY, { fn = function()
      self:nudgeKey(NUDGE_TIME, TIME_KEY); self:askTime() end }))
   -- Ending the end that is set.
   table.insert(m, { title = "-" })
   table.insert(m, self:keyItem("終わった", DONE_KEY, { fn = function() self:doneEarly(false) end,
                                disabled = not ((s.deadline and L.can_finish(s.from)) or s.paused) },
                                "作業が済んだ。幕を出さずに終わりを消し、早く終われたと記録する"))
   table.insert(m, self:keyItem("終わりを消す", nil, { fn = function() self:hide(); self:clearDeadline() end,
                                disabled = not s.deadline }, "やめるだけ。幕は出ない（済んだとは数えない）"))
   table.insert(m, self:keyItem("今すぐ暗くする", nil,
                                { fn = function() self:setDeadline(os.time()); self:step() end },
                                "いま幕を下ろす"))
   if self.focusing then
      table.insert(m, self:keyItem("集中をやめる", FOCUS_KEY, { fn = function() self:stopFocus("owner") end },
                                   "ほかのアプリを明るく戻す"))
   else
      -- The menu bar click leaves the app in front where it was, so this keeps the app being worked in.
      table.insert(m, self:keyItem("集中", FOCUS_KEY, { fn = function()
                                      if self:focus({}) then self:nudgeKey(NUDGE_FOCUS, FOCUS_KEY) end end,
                                   disabled = not (s.deadline and s.deadline > now) },
                                   "今のアプリ以外を終わりまで暗くする（終わりを決めた時だけ）"))
   end
   -- Settings, trials and the curtain's keys: looked up now and then, so each is one submenu.
   table.insert(m, { title = "-" })
   table.insert(m, { title = "表示の設定", menu = {
      self:keyItem("マウスのそばのメーターを常に出す", nil, { checked = self:pointerMode() == "always",
         fn = function() self:setPointerMode(self:pointerMode() == "always" and "marks" or "always") end },
         "オフなら残り2分と1分の時だけ出す"),
      self:keyItem("アプリを替えた時にやることを出す", nil, { checked = self:flag("switch"),
         fn = function() self:setFlag("switch", not self:flag("switch")) end },
         "別のアプリが前に来ると、決めた「やること」を3秒出す"),
      self:keyItem("戻ってきた時にやることを出す", nil, { checked = self:flag("return"),
         fn = function() self:setFlag("return", not self:flag("return")) end },
         "5分以上離れて戻ると「さっきやってたこと」を6秒出す"),
   } })
   -- Every look the curtain and the pointer can take, tried without waiting for an end. A trial changes no
   -- state and logs nothing. Extensions find this submenu by its title and add rows to it.
   local function hold(left) return function() self:previewMeter(left, 0, TRIAL_NOTE) end end
   table.insert(m, { title = "試す", menu = {
      { title = "幕", disabled = true },
      { title = "  初めて（数字キーで続ける）", fn = function() self:preview(0, 0) end },
      { title = "  過ぎて11分", fn = function() self:preview(11, 0) end },
      { title = "  延長3回目・過ぎて31分（Esc 長押し）", fn = function() self:preview(31, 2) end },
      { title = "  夜の自動の終わり（Enter なし）", fn = function() self:preview(0, 0, "daily") end },
      { title = "-" },
      { title = "マウスのそばのメーター", disabled = true },
      { title = "  流れる（130秒を13秒で）", fn = function() self:previewMeter(130, 10, TRIAL_NOTE) end },
      { title = "  流れる・やること無し", fn = function() self:previewMeter(130, 10, nil) end },
      { title = "  残り5分", fn = hold(300) },
      { title = "  残り2分", fn = hold(120) },
      { title = "  残り1分", fn = hold(60) },
      { title = "  残り30秒", fn = hold(30) },
      { title = "-" },
      { title = "やることの出し直し", disabled = true },
      { title = "  アプリを替えた時", fn = function() self.lastFlash = nil
         self:flashNote("やること: " .. TRIAL_NOTE, 3) end },
      { title = "  戻ってきた時", fn = function() self.lastFlash = nil
         self:flashNote("さっきやってたこと: " .. TRIAL_NOTE, 6) end },
   } })
   -- The keys that work on the curtain itself, where they can be looked up before it comes.
   local keys = {}
   for _, k in ipairs(CURTAIN_KEYS) do table.insert(keys, self:keyItem(k[1], k[2], { disabled = true })) end
   table.insert(m, { title = "幕が出た時のキー", menu = keys })
   return m
end

--- Curtain:start()
--- Method
--- Loads the saved state and starts the menu bar item, the key tap and the timers.
function obj:start()
   self:stop()
   self:refreshOffset()
   self.s = { deadline = nil, snooze_until = nil, shown = false, from = nil, paused = nil, paused_at = nil }
   self.canvases = {}
   self.passing = {}
   self.escTap = self:makeEscTap()
   self.chooser = self:makeChooser()
   self.menu = hs.menubar.new()
   local icon = curtainIcon({ white = 0 }, true)
   if icon then self.menu:setIcon(icon, true) end
   self.menuMark = icon and "" or "⏳"
   self.menu:setMenu(function() return self:menuItems() end)
   self.focusKey = hs.hotkey.bind(FOCUS_MODS, FOCUS_LETTER, function() self:toggleFocus() end)
   self.timeKey = hs.hotkey.bind(TIME_MODS, TIME_LETTER, function() self:askFromKeys() end)
   self.doneKey = hs.hotkey.bind(DONE_MODS, DONE_LETTER, function() self:doneEarly(true) end)
   -- A host without URL events (a test's stub) just has no link.
   if hs.urlevent and hs.urlevent.bind then hs.urlevent.bind("curtain", function() self:askFromKeys() end) end
   -- A screen plugged in or resized while the curtain is up gets covered too.
   self.screens = hs.screen.watcher.new(function()
      if self.s.shown then
         -- Only the canvases are rebuilt: a hold in progress and a half-answered question go on.
         for _, c in ipairs(self.canvases) do c:delete() end
         self.canvases = {}
         self:show(true)
      end
   end)
   self.screens:start()
   self:trimLog()
   self:loadDeadline()
   self:loadPaused()
   self.openSince, self.openSaved = X.open_resume(readLine(path(self, "open-since")), os.time()), 0
   if self.peekKey then
      self.peekHotkey = hs.hotkey.bind(self.peekKey[1], self.peekKey[2], function() self:peek() end)
   end
   self:log("load", self.s.deadline and (self:clock(self.s.deadline) .. " " .. (self.s.from or "chosen")) or "")
   self:refreshMenu()
   -- Every 15 seconds: the curtain may come up up to that late, which is fine for an end time.
   self.tick = hs.timer.doEvery(15, function() self:step() end)
   -- The 15s tick is too slow for a countdown in seconds. Twice a second, so a timer that drifts across
   -- a second boundary never shows one second twice; at the end it runs step() so the curtain is on time.
   self.secondTimer = hs.timer.doEvery(0.5, function()
      local now, d = os.time(), self.s.deadline
      self:memoryStep()
      if not d or now - d > 1 then if not self.pointerPreview then self:dropHint() end; return end
      if now >= d then self:step(); return end
      if d - now <= COUNTDOWN_SECONDS then self:refreshMenu() end
      self:pointerHint(now, d)
   end)
   self:step()
   self:startAppWatcher()
   return self
end

--- Curtain:stop()
--- Method
--- Takes the curtain down and stops everything start() started. The end time stays saved.
function obj:stop()
   self:stopFocus("stop")
   if self.s and self.s.shown then self:hide() end
   self:dropHint()
   if self.appWatcher then self.appWatcher:stop(); self.appWatcher = nil end
   for _, k in ipairs({ "tick", "secondTimer", "holdTimer", "drainTimer", "clockTimer", "graceTimer" }) do
      if self[k] then self[k]:stop(); self[k] = nil end
   end
   if self.escTap then self.escTap:stop(); self.escTap = nil end
   if self.screens then self.screens:stop(); self.screens = nil end
   if self.menu then self.menu:delete(); self.menu = nil end
   if self.focusKey then self.focusKey:delete(); self.focusKey = nil end
   if self.timeKey then self.timeKey:delete(); self.timeKey = nil end
   if self.doneKey then self.doneKey:delete(); self.doneKey = nil end
   if self.peekHotkey then self.peekHotkey:delete(); self.peekHotkey = nil end
   if hs.urlevent and hs.urlevent.bind then hs.urlevent.bind("curtain", nil) end
   if self.chooser then self.chooser:delete(); self.chooser = nil end
   return self
end

return obj
