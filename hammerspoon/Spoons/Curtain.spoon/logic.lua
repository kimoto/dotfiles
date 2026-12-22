-- What the curtain should do at a given moment, kept apart from Hammerspoon so
-- it can be tested with plain Lua (test/curtain_logic_test.lua at the repo root).
-- tz everywhere: seconds the owner's clock is ahead of UTC, whatever zone the Mac is in.
-- windows/autohotkey/curtain-logic.ahk ports these rules for Windows: change both together.
local M = {}

-- Esc must be held this long to lift the curtain, so a reflex press is not enough.
M.HOLD_SECONDS = 5
-- A lifted curtain comes back after this, if the Mac is still in use.
M.SNOOZE_SECONDS = 5 * 60

-- While Esc is held: the share of the hold still to go (1 at the press, 0 at the lift) for the ring,
-- and the whole seconds left for the text.
function M.hold_left(elapsed, total)
   local f = 1 - elapsed / total
   if f < 0 then f = 0 elseif f > 1 then f = 1 end
   return f, math.max(0, math.ceil(total - elapsed))
end

-- Going on is one number key, and the key is the owner's own estimate of how long until a stopping
-- point: when the reasons were asked instead, 20 of 25 answers were the same pair, so they told
-- nothing. An estimate can be checked: the next curtain either ends in done (it held) or not.
-- A side track gets its own key, as the one answer that did vary.
M.MAIN, M.SIDE = "本題", "脇道"
M.EXTENDS = {
   { minutes = 5, track = M.MAIN },
   { minutes = 10, track = M.MAIN },
   { minutes = 15, track = M.MAIN },
   { minutes = 5, track = M.SIDE },
}
M.NO_ANSWER = "なし"

-- The extension for number key n, or nil for a key that is not one.
function M.extend_of(n) return M.EXTENDS[n] end

-- The choices as one line for the curtain, "1 5分　2 10分　3 15分　4 脇道5分". Short on purpose: the
-- screen is read in a second, so each choice is a number and its minutes.
function M.extend_line()
   local out = {}
   for i, e in ipairs(M.EXTENDS) do
      out[i] = i .. " " .. (e.track == M.SIDE and M.SIDE or "") .. e.minutes .. "分"
   end
   return table.concat(out, "　")
end

-- The text under the end time. The choices are drawn as chips (chips_shown), so only Enter (the work is
-- done) rides here, where it works, or the Esc hold that comes first.
function M.hint_line(quick, asking, can_finish, hold_secs)
   local done = can_finish and ("Enter " .. M.DONE) or ""
   if asking then return "" end
   if quick then return done end
   return "Esc を" .. hold_secs .. "秒押し続ける" .. (can_finish and ("　　" .. done) or "")
end

function M.chips_shown(quick, asking) return quick or asking == true end

-- The clock goes from white to amber (15 minutes past the end) to red (30): lateness seen as colour, with
-- no shape to decode. Before the end it stays white.
local WHITE, AMBER, RED = { 0.95, 0.95, 0.95 }, { 1, 0.65, 0.3 }, { 0.95, 0.3, 0.3 }
local function mix(a, b, t)
   return { red = a[1] + (b[1] - a[1]) * t, green = a[2] + (b[2] - a[2]) * t, blue = a[3] + (b[3] - a[3]) * t }
end
function M.clock_color(now, deadline)
   local over = math.max(0, now - deadline) / 60
   if over <= 15 then return mix(WHITE, AMBER, over / 15) end
   return mix(AMBER, RED, math.min(1, (over - 15) / 15))
end

-- The end time and how it stands, "17:20 に終わり・過ぎて 3分".
function M.sub_line(clock, past) return clock .. " に終わり・" .. past end

-- A number or Enter pressed with ⌘, ⌃ or ⌥ is a shortcut for something else, not an answer: ⌘⇧4 once
-- lifted the curtain as "4 脇道5分" when the owner reached for a screenshot. flags: { cmd, ctrl, alt, shift }.
function M.is_answer(flags) return not (flags.cmd or flags.ctrl or flags.alt) end

-- The system's screenshot shortcuts (⌘⇧3, 4, 5; with ⌃ to the clipboard). They go through the curtain, which
-- is what the owner wants a picture of, so nothing is hidden by the key tap swallowing them.
function M.is_screenshot_key(key, flags)
   return (flags.cmd and flags.shift and (key == "3" or key == "4" or key == "5")) == true
end

-- The log line for a lift: "10分 本題 1回目 8秒" (the minutes, the track, which lift of this end,
-- and how long after the curtain came up the key was pressed); "なし" and the rest when no key was.
function M.extend_detail(e, nth, after)
   return (e and (e.minutes .. "分 " .. e.track) or M.NO_ANSWER) .. " " .. nth .. "回目 " .. math.floor(after) .. "秒"
end

-- The first QUICK_LIFTS lifts of an end take a number key alone. After that, and from the first
-- lift of an automatic end when hold_auto is set (the end of the night is there to be kept), the
-- Esc hold comes first: the weight goes where going on turns into a chain (12 lifts in one night).
M.QUICK_LIFTS = 2
function M.needs_hold(lifts, auto, hold_auto)
   return (lifts or 0) >= M.QUICK_LIFTS or (auto and hold_auto) == true
end

-- A way out if the curtain itself goes wrong (the questions stuck on screen): typing this word lifts
-- at once. A word, not a chord: Caps Lock is a four-modifier key on this Mac, so any modifier chord
-- is one reflex away. The lift is logged as EMERGENCY and counted like any other.
M.EMERGENCY = "非常口"
M.EMERGENCY_WORD = "exit"

-- How much of the word is typed after `key` (a key name, "e"), given `typed` letters before it:
-- a wrong key starts again, from 1 when it is the first letter. Done when it equals #EMERGENCY_WORD.
function M.emergency_step(typed, key)
   local w = M.EMERGENCY_WORD
   if w:sub(typed + 1, typed + 1) == key then return typed + 1 end
   return w:sub(1, 1) == key and 1 or 0
end

-- Saying the work is done (Enter) takes the curtain down at once and removes the end, logged as
-- done, so an end set for one task can be closed when the task is. Only for an end the owner chose:
-- an automatic end was not set for a task, so Enter there would only be a way out with no hold.
M.DONE = "終わった"
function M.can_finish(from) return not M.auto_from(from) end
-- Enter and the number keys count only this long after the curtain came up, so a key that was
-- being typed as it appears neither removes the end nor extends it by accident. Hands that were
-- already still (no input for KEY_IDLE_SECONDS before it came up) were typing nothing, so they wait
-- only KEY_MIN_SECONDS, about a reflex, for a key meant for what was on screen. A longer stillness
-- (GONE_SECONDS: away, or a Mac waking from sleep) gets the full wait, for the keys typed to get back in.
-- One second, not three: at three a press meant for the curtain was often swallowed and had to be repeated.
M.KEY_GRACE_SECONDS = 1
M.KEY_IDLE_SECONDS = 1
M.KEY_MIN_SECONDS = 0.5
function M.key_wait(idle_before)
   idle_before = idle_before or 0
   local still = idle_before >= M.KEY_IDLE_SECONDS and idle_before < M.GONE_SECONDS
   return still and M.KEY_MIN_SECONDS or M.KEY_GRACE_SECONDS
end
function M.keys_ready(shown_for, idle_before) return shown_for >= M.key_wait(idle_before) end
-- Whole seconds until the keys count, for the line a key pressed too early shows: without it the
-- press does nothing visible, and the owner presses again and again until one lands.
function M.grace_left(shown_for, idle_before)
   return math.max(0, math.ceil(M.key_wait(idle_before) - shown_for))
end

-- Each lift for the same end makes the next hold longer: 5, 10, 15 … seconds, up to 30. The weight
-- is on going on again and again, not on an answer, so an honest "side track" costs no more than
-- "main task" and the log stays worth reading.
M.MAX_HOLD_SECONDS = 30
function M.hold_seconds(lifts)
   return math.min(M.HOLD_SECONDS * ((lifts or 0) + 1), M.MAX_HOLD_SECONDS)
end

-- What a finished Esc hold does: the first asks how long, one held while asking lifts without an answer.
function M.after_hold(asking) return asking and "lift" or "ask" end

-- How the end stands when the work is done or the curtain is up: "早く N分" before it, "ちょうど今" in its
-- first minute, then "過ぎて N分".
function M.past(now, deadline)
   -- Done before the end came: the time chosen was more than enough.
   if deadline - now >= 60 then return "早く " .. M.left(now, deadline) end
   if now - deadline < 60 then return "ちょうど今" end
   return "過ぎて " .. M.left(deadline, now)
end

-- Idle this long, counted from the deadline, means the owner walked away: the
-- deadline is done. Idle that began before the deadline (a video watched
-- without touching the keys) does not count, so the curtain still comes up.
M.GONE_SECONDS = 10 * 60

-- A deadline older than this belongs to an earlier sitting: dropped on load and
-- cleared when met, since a closed lid stops the idle count from ever reaching GONE.
M.STALE_SECONDS = 3 * 3600

-- s: { deadline = epoch|nil, snooze_until = epoch|nil, shown = bool }
-- Returns "show", "hide", "clear" (forget the deadline and hide) or nil.
function M.decide(s, now, idle)
   if not s.deadline or now < s.deadline then
      return s.shown and "hide" or nil
   end
   if now - s.deadline >= M.STALE_SECONDS then return "clear" end
   if idle >= M.GONE_SECONDS and now - idle >= s.deadline then return "clear" end
   if s.shown then return nil end
   if s.snooze_until and now < s.snooze_until then return nil end
   return "show"
end

-- "12:30" or "1230" to the next such time after now (tomorrow if already past).
function M.parse_time(text, now, tz)
   local h, m = (text or ""):match("^%s*(%d%d?):?(%d%d)%s*$")
   h, m = tonumber(h), tonumber(m)
   if not h or h > 23 or m > 59 then return nil end
   local local_now = now + tz
   local day_start = local_now - local_now % 86400
   local t = day_start + h * 3600 + m * 60
   if t <= local_now then t = t + 86400 end
   return t - tz
end

-- The next n half-hour marks after now, at least 10 minutes ahead so a pick is
-- never one that fires straight away. Epochs, for the "この時刻に" menu.
function M.slots(now, tz, n)
   local out, t = {}, now + 10 * 60
   t = t - (t + tz) % 1800 + 1800
   if (t - now) - 1800 >= 10 * 60 then t = t - 1800 end
   for i = 1, n do out[i] = t + (i - 1) * 1800 end
   return out
end

-- "2時間5分" / "7分" / "1分未満" until the deadline, for the menu bar.
function M.left(now, deadline)
   local m = math.floor((deadline - now) / 60)
   if m < 1 then return "1分未満" end
   if m < 60 then return m .. "分" end
   return math.floor(m / 60) .. "時間" .. (m % 60 > 0 and (m % 60 .. "分") or "")
end

-- Time left to the second, "12:34" or "1:02:03", for the menu bar's countdown.
function M.countdown(now, deadline)
   local left = math.max(0, deadline - now)
   local h, m, sec = math.floor(left / 3600), math.floor(left % 3600 / 60), left % 60
   if h > 0 then return string.format("%d:%02d:%02d", h, m, sec) end
   return string.format("%d:%02d", m, sec)
end

-- Seconds left at which a small note appears beside the pointer: the menu bar alone was missed while
-- working. Two marks, not a running clock there, so it warns without sitting in the way.
M.HINT_MARKS = { 120, 60 }
-- A mark is still worth showing this late (a sleeping Mac, a slow timer), not later: by then the
-- next mark or the curtain itself says it better.
M.HINT_LATE_SECONDS = 15
function M.hint_due(left, shown)
   for _, mark in ipairs(M.HINT_MARKS) do
      if left <= mark and left > mark - M.HINT_LATE_SECONDS and not shown[mark] then return mark end
   end
   return nil
end

-- The meter beside the pointer: time left as a bar, full at METER_SECONDS or more, emptying to the end,
-- white then amber (two minutes) then red (one). A bar is read without reading anything.
M.METER_SECONDS = 600
function M.meter_share(left) return math.max(0, math.min(1, left / M.METER_SECONDS)) end
function M.meter_color(left)
   if left <= 60 then return mix(RED, RED, 0) end
   if left <= 120 then return mix(AMBER, AMBER, 0) end
   return mix(WHITE, WHITE, 0)
end

-- Seconds between looks at the pointer. The look is a position read that returns at once when the
-- pointer has not moved, so 60 Hz costs nothing at rest and stops the meter lagging a moving pointer.
M.METER_FOLLOW_SECONDS = 1 / 60

-- How smoothly the pointer meter followed: the time between two moves of it while the pointer kept
-- moving. A gap over FOLLOW_STRETCH_SECONDS is the owner pausing, not lag, so it starts a new stretch.
M.FOLLOW_STRETCH_SECONDS = 0.25
function M.follow_new() return { moves = 0, gaps = 0, sum = 0, max = 0 } end
function M.follow_add(st, t)
   st.moves = st.moves + 1
   local gap = st.last and t - st.last
   if gap and gap <= M.FOLLOW_STRETCH_SECONDS then
      st.gaps, st.sum, st.max = st.gaps + 1, st.sum + gap, math.max(st.max, gap)
   end
   st.last = t
end
-- The log detail for one meter's life, or nil when too little moved to say anything.
function M.follow_line(st)
   if st.gaps < 1 then return nil end
   return string.format("%d回 平均 %dms 最大 %dms", st.moves,
      math.floor(st.sum / st.gaps * 1000 + 0.5), math.floor(st.max * 1000 + 0.5))
end
-- Whether the meter is up. "always" keeps it while any time is left; "marks" shows it for a flash at
-- the first mark and then stays for the last minute, so the end is never a surprise. A task note does
-- not keep it up: a meter that never leaves the pointer is in the way for the whole end, and the note
-- still rides along whenever the meter shows.
M.POINTER_LAST_SECONDS = 60
function M.pointer_visible(mode, left, flashing)
   if left <= 0 then return false end
   if mode == "always" then return true end
   return flashing or left <= M.POINTER_LAST_SECONDS
end

-- What the owner is about to do, typed after the time in the picker: "25 資料を作る". The first word is
-- the time; the rest is the note, unless it is only digits ("12 30" is still one time). Kept to one
-- line of NOTE_MAX characters where it is shown.
M.NOTE_MAX = 24
function M.split_note(query)
   local q = (query or ""):gsub("^%s+", ""):gsub("%s+$", "")
   local first, rest = q:match("^(%S+)%s+(.+)$")
   if not first or not rest:find("[^%d:%s]") then return q, "" end
   return first, rest
end

function M.clip_note(note)
   local chars = {}
   for ch in note:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
   if #chars <= M.NOTE_MAX then return note end
   return table.concat(chars, "", 1, M.NOTE_MAX) .. "…"
end

-- Minutes from now, the way the owner sets nearly every end: the menu's rows, and the first rows of the
-- picker. 2 and 5 on purpose (short focus blocks). The empty picker leads with the first
-- MINUTES_PICKED, which covered all but one of the owner's own picks in two weeks of logs.
M.MINUTES = { 2, 5, 10, 15, 25, 50, 90 }
M.MINUTES_PICKED = 5
-- Three hours: past that, digits are a time ("945"), not minutes.
M.MINUTES_MAX = 180

-- Minutes the picker offers ahead of its times. Typed digits from 1 to MINUTES_MAX are minutes too,
-- so "25" then Enter is 25 minutes from now; a time with a colon is never minutes.
function M.minute_choices(query)
   local raw = query or ""
   if raw:find(":") then return {} end
   local q = raw:gsub("%D", "")
   if q == "" then
      local out = {}
      for i = 1, M.MINUTES_PICKED do out[i] = M.MINUTES[i] end
      return out
   end
   local n = tonumber(q)
   if #q <= 3 and n >= 1 and n <= M.MINUTES_MAX then return { n } end
   return {}
end

-- Times offered by the Caps Lock+T picker after its minutes, at least 5 minutes ahead and less
-- than 14 hours, so a mistyped time cannot set tomorrow. With no query: every
-- 10 minutes. With digits: every minute whose "HHMM" starts with them, then
-- those whose "HMM" (hour without its zero) does, 10-minute marks first in
-- each, at most 40. So "10" is 10:xx, "123" is 12:3x then 1:23, "945" is 9:45.
-- A time with a colon ("1:23") is taken as that time and comes first.
M.PICK_MAX = 40
function M.time_choices(now, tz, query)
   local q = (query or ""):gsub("%D", "")
   local first = now + 5 * 60
   if q == "" then
      local out, t = {}, first - (first + tz) % 600
      if t < first then t = t + 600 end
      while t < now + 14 * 3600 do out[#out + 1] = t; t = t + 600 end
      return out
   end
   local buckets = { {}, {}, {}, {} } -- HHMM mark, HHMM other, HMM mark, HMM other
   local t = first - (first + tz) % 60
   if t < first then t = t + 60 end
   while t < now + 14 * 3600 do
      local hhmm = os.date("!%H%M", t + tz)
      local mark = (t + tz) % 600 == 0 and 0 or 1
      if hhmm:sub(1, #q) == q then
         table.insert(buckets[1 + mark], t)
      elseif hhmm:sub(1, 1) == "0" and hhmm:sub(2, 1 + #q) == q then
         table.insert(buckets[3 + mark], t)
      end
      t = t + 60
   end
   local out = {}
   local exact = (query or ""):find("%d:%d%d") and M.parse_time(query, now, tz)
   if exact and exact >= first and exact < now + 14 * 3600 then out[1] = exact end
   for _, b in ipairs(buckets) do
      for _, x in ipairs(b) do
         if #out < M.PICK_MAX and x ~= out[1] then out[#out + 1] = x end
      end
   end
   return out
end

-- A fixed end every night ("HH:MM"): the next such time, if at least a minute and
-- under 14 hours away and later than skip (an end the owner removed). So a late start does not
-- stretch the evening: the end stays where it is whatever time the evening started.
function M.daily_end(now, tz, hhmm, skip)
   local t = M.parse_time(hhmm, now, tz)
   if not t then return nil end
   if t < now + 60 or t >= now + 14 * 3600 or t <= (skip or 0) then return nil end
   return t
end

-- Several fixed ends (the daily-end file, one per line): "daily HH:MM", "weekday HH:MM" or
-- "weekend HH:MM"; a bare "HH:MM" is daily. So a weekday can have an afternoon end and the end of
-- the night both. A weekday/weekend line counts by the owner's day the end falls on. Returns the
-- earliest one daily_end accepts.
function M.daily_ends(now, tz, conf, skip)
   local best
   for line in (conf or ""):gmatch("[^\n]+") do
      local kind, hhmm = line:match("^%s*(%a+)%s+(%S+)%s*$")
      if not kind then kind, hhmm = "daily", line:match("^%s*(%S+)%s*$") end
      local t = hhmm and M.daily_end(now, tz, hhmm, skip)
      if t then
         local wday = os.date("!*t", t + tz).wday
         local weekend = wday == 1 or wday == 7
         local ok = kind == "daily" or (kind == "weekday" and not weekend) or (kind == "weekend" and weekend)
         if ok and (not best or t < best) then best = t end
      end
   end
   return best
end

-- Ends the curtain set by itself (from = "daily" or a name the config adds), rather than
-- the owner deciding: removing one on purpose remembers it as skipped, and it cannot be paused.
function M.auto_from(from)
   return from ~= nil and from ~= ""
end

-- Pause (⏸) is for an end the owner chose, before it comes: an automatic end is not
-- a countdown the owner started, and one that came is the curtain's business, lifted only by Esc.
function M.can_pause(s, now)
   return s.deadline ~= nil and s.deadline > now and not s.shown and not s.from
end

-- Resume (▶) with `left` seconds: the new end, or "wait" while an end has come (the curtain is up
-- or snoozed). The paused end was chosen, so like any chosen time it replaces an automatic end
-- armed meanwhile, sooner or later.
function M.resume_plan(s, now, left)
   if s.deadline and s.deadline <= now then return "wait" end
   return now + left
end

-- The share of the countdown left, as `cells` cells for the menu bar (▰ left, ▱ gone): the owner
-- wanted to see it as a proportion. Rounded up, so the last cell stays until the end comes.
function M.bar(now, start, deadline, cells)
   if not start or not deadline or now >= deadline then return nil end
   if start > now then start = now end
   local total = deadline - start
   if total <= 0 then return nil end
   local full = math.ceil((deadline - now) / total * cells)
   if full > cells then full = cells end
   return string.rep("▰", full) .. string.rep("▱", cells - full)
end

-- What the key tap does with one event. While the curtain is up it eats everything.
-- The key that lifted it (Esc held, or the number key that answered last) is still down: its repeats
-- and its release would land in the app in front, so they are eaten too, and the release ends that.
function M.tap_action(shown, draining, is_lifting_key, is_up)
   if shown then return "swallow" end
   if not (draining and is_lifting_key) then return "pass" end
   if is_up then return "swallow_stop" end
   return "swallow"
end

-- An Esc press starts the hold only when no hold runs and the press is not spent: the press that
-- brought the questions up is, until released, so skipping them takes a release and a second press,
-- never the same press held a little long.
function M.starts_hold(holding, spent) return not holding and not spent end

-- How long after the lift a still-held key is eaten at most, in case its release never arrives.
M.DRAIN_SECONDS = 10

-- Focus: until the end time, every app but the listed ones is dimmed.
-- The app names a request lists (its decoded JSON, {"apps":[...]}): names only, trimmed, at most
-- FOCUS_MAX_APPS, so a malformed request cannot make the redraw walk a long list.
M.FOCUS_MAX_APPS = 8
function M.focus_apps(decoded)
   local out = {}
   local apps = type(decoded) == "table" and decoded.apps or nil
   if type(apps) ~= "table" then return out end
   for _, a in ipairs(apps) do
      if type(a) == "string" then
         a = a:match("^%s*(.-)%s*$")
         if a ~= "" and #a <= 64 then out[#out + 1] = a end
      end
      if #out >= M.FOCUS_MAX_APPS then break end
   end
   return out
end

-- Why a running focus ends now, or nil: its end came (even when the curtain could not show), the
-- curtain came, or the end it was started for moved or went. The other reasons are the owner's key
-- (owner), a request to stop (off) and the Spoon stopping (stop).
M.FOCUS_END = { time = true, curtain = true, moved = true, owner = true, off = true, stop = true, done = true }
function M.focus_should_end(focus_until, deadline, shown, now)
   if shown then return "curtain" end
   if now >= focus_until then return "time" end
   if deadline ~= focus_until then return "moved" end
   return nil
end

-- What to paint over the dark, back to front, from the windows on screen front to back
-- ({ kept = bool, frame = rect }): a kept window is cleared, and any window in front of one is
-- darkened again, so an app brought over the work does not show through it. Windows behind every
-- kept one are already dark and left out.
function M.focus_cuts(wins)
   local out, seen = {}, false
   for i = #wins, 1, -1 do
      local w = wins[i]
      seen = seen or w.kept
      if seen then out[#out + 1] = { frame = w.frame, clear = w.kept } end
   end
   return out
end

-- The part of rect r inside screen frame f, in f's own coordinates (a canvas on f), or nil.
function M.clip_local(r, f)
   local x1, y1 = math.max(r.x, f.x), math.max(r.y, f.y)
   local x2, y2 = math.min(r.x + r.w, f.x + f.w), math.min(r.y + r.h, f.y + f.h)
   if x2 <= x1 or y2 <= y1 then return nil end
   return { x = x1 - f.x, y = y1 - f.y, w = x2 - x1, h = y2 - y1 }
end

return M
