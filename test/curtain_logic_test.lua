-- The Curtain spoon's rules (hammerspoon/Spoons/Curtain.spoon/logic.lua) in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/curtain_logic_test.lua (test/curtain_logic.bats does).
local L = dofile("hammerspoon/Spoons/Curtain.spoon/logic.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

eq("finish: an end the owner chose", L.can_finish(nil), true)
eq("past: done well before the end", L.past(1000, 1000 + 25 * 60), "早く 25分")
eq("past: within a minute is now", L.past(1000, 1030), "ちょうど今")
eq("past: after the end", L.past(1000 + 5 * 60, 1000), "過ぎて 5分")
eq("finish: chosen, saved as empty", L.can_finish(""), true)
eq("finish: not the daily end", L.can_finish("daily"), false)
eq("keys: not straight after the curtain comes up", L.keys_ready(L.KEY_GRACE_SECONDS - 0.1), false)
eq("keys: after the grace", L.keys_ready(L.KEY_GRACE_SECONDS), true)
eq("keys: a reflex is still swallowed when the hands were still", L.keys_ready(0.1, L.KEY_IDLE_SECONDS), false)
eq("keys: soon when the hands were still", L.keys_ready(L.KEY_MIN_SECONDS, L.KEY_IDLE_SECONDS), true)
eq("keys: away or asleep waits in full", L.keys_ready(L.KEY_MIN_SECONDS, L.GONE_SECONDS), false)
eq("grace: what is left follows the shorter wait", L.grace_left(0.2, L.KEY_IDLE_SECONDS), 1)
eq("keys: typing just before it came up waits", L.keys_ready(L.KEY_MIN_SECONDS, L.KEY_IDLE_SECONDS - 0.2), false)
eq("grace: a key typed as it comes up waits one second", L.grace_left(0.2), 1)
eq("grace: under a second left is 1", L.grace_left(L.KEY_GRACE_SECONDS - 0.5), 1)
eq("grace: none left once ready", L.grace_left(L.KEY_GRACE_SECONDS + 1), 0)
eq("extend 1", L.extend_of(1).minutes, 5)
eq("extend 3", L.extend_of(3).minutes, 15)
eq("extend 3 is the main task", L.extend_of(3).track, L.MAIN)
eq("extend 4 is a side track", L.extend_of(4).track, L.SIDE)
eq("no extend 5", L.extend_of(5), nil)
eq("extend line", L.extend_line(), "1 5分　2 10分　3 15分　4 脇道5分")
-- What the curtain says: the choices and nothing else, one line each.
eq("hint: Enter beside the chips", L.hint_line(true, false, true, 5), "Enter 終わった")
eq("hint: nothing beside the chips for an automatic end", L.hint_line(true, false, false, 5), "")
eq("hint: the hold first", L.hint_line(false, false, true, 10), "Esc を10秒押し続ける　　Enter 終わった")
eq("hint: asking shows only the chips", L.hint_line(false, true, true, 10), "")
eq("chips: shown when a number key answers", L.chips_shown(true, false), true)
eq("chips: shown while asking", L.chips_shown(false, true), true)
eq("chips: hidden before the hold", L.chips_shown(false, false), false)
local function rgb(c) return string.format("%.2f %.2f %.2f", c.red, c.green, c.blue) end
eq("clock: white before the end", rgb(L.clock_color(100, 200)), "0.95 0.95 0.95")
eq("clock: white at the end", rgb(L.clock_color(200, 200)), "0.95 0.95 0.95")
eq("clock: amber after 15 minutes", rgb(L.clock_color(200 + 900, 200)), "1.00 0.65 0.30")
eq("clock: red after 30 minutes", rgb(L.clock_color(200 + 1800, 200)), "0.95 0.30 0.30")
eq("clock: no redder after that", rgb(L.clock_color(200 + 9000, 200)), "0.95 0.30 0.30")
eq("clock: two thirds to amber", rgb(L.clock_color(200 + 600, 200)), "0.98 0.75 0.52")
eq("meter: full at ten minutes or more", L.meter_share(900), 1)
eq("meter: half at five minutes", L.meter_share(300), 0.5)
eq("meter: empty at the end", L.meter_share(0), 0)
eq("meter: empty past it", L.meter_share(-5), 0)
eq("meter colour: calm", L.meter_color(300).red < L.meter_color(100).red, true)
eq("meter colour: red in the last minute", rgb(L.meter_color(60)), "0.95 0.30 0.30")
eq("meter colour: amber in the last two", rgb(L.meter_color(120)), "1.00 0.65 0.30")
eq("pointer: always mode shows with time left", L.pointer_visible("always", 500, false), true)
eq("pointer: nothing once the end is here", L.pointer_visible("always", 0, false), false)
eq("pointer: marks mode is quiet far from the end", L.pointer_visible("marks", 500, false), false)
eq("pointer: marks mode shows during a flash", L.pointer_visible("marks", 500, true), true)
eq("pointer: marks mode stays in the last minute", L.pointer_visible("marks", 60, false), true)
eq("pointer: marks mode just before the last minute is quiet", L.pointer_visible("marks", 61, false), false)
local function split(q) local a, b = L.split_note(q); return a .. "|" .. b end
eq("note: a time alone", split("25"), "25|")
eq("note: a time and a task", split("25 資料を作る"), "25|資料を作る")
eq("note: extra spaces", split("  25   資料 を 作る "), "25|資料 を 作る")
eq("note: a time with a colon", split("12:30 会議の準備"), "12:30|会議の準備")
eq("note: digits typed with a space stay one time", split("12 30"), "12 30|")
eq("note: only a note-less query", split(""), "|")
eq("note: a long note is cut", #L.clip_note(string.rep("あ", 40)) <= 3 * 24 + 3, true)
eq("note: short stays", L.clip_note("資料"), "資料")
eq("pointer: a task note keeps the meter up", L.pointer_visible("marks", 500, false, true), true)
eq("pointer: no note, no change", L.pointer_visible("marks", 500, false, false), false)
eq("sub: the end and how it stands", L.sub_line("17:20", "過ぎて 3分"), "17:20 に終わり・過ぎて 3分")
-- A shortcut for the system screenshot must not answer the curtain, and must reach the system.
local function keys(c, s, a, ctl) return { cmd = c, shift = s, alt = a, ctrl = ctl } end
eq("answer: a bare number is an answer", L.is_answer(keys()), true)
eq("answer: shift alone still is one (the 4 of a typed $)", L.is_answer(keys(false, true)), true)
eq("answer: cmd+shift+4 is no answer", L.is_answer(keys(true, true)), false)
eq("answer: ctrl+number is no answer", L.is_answer(keys(false, false, false, true)), false)
eq("answer: alt+number is no answer", L.is_answer(keys(false, false, true)), false)
eq("shot: cmd+shift+3", L.is_screenshot_key("3", keys(true, true)), true)
eq("shot: cmd+shift+4", L.is_screenshot_key("4", keys(true, true)), true)
eq("shot: cmd+shift+5", L.is_screenshot_key("5", keys(true, true)), true)
eq("shot: to the clipboard with ctrl", L.is_screenshot_key("4", keys(true, true, false, true)), true)
eq("shot: cmd+4 alone is not one", L.is_screenshot_key("4", keys(true, false)), false)
eq("shot: shift+4 alone is not one", L.is_screenshot_key("4", keys(false, true)), false)
eq("shot: another key with the pair is not one", L.is_screenshot_key("6", keys(true, true)), false)
eq("extend detail", L.extend_detail(L.extend_of(2), 1, 8.7), "10分 本題 1回目 8秒")
eq("extend detail: a side track", L.extend_detail(L.extend_of(4), 2, 12), "5分 脇道 2回目 12秒")
eq("extend detail: no key", L.extend_detail(nil, 3, 40), "なし 3回目 40秒")
eq("quick: first lift of a chosen end", L.needs_hold(0, false, true), false)
eq("quick: no count yet", L.needs_hold(nil, false, true), false)
eq("quick: second lift", L.needs_hold(L.QUICK_LIFTS - 1, false, true), false)
eq("hold: from the third lift", L.needs_hold(L.QUICK_LIFTS, false, true), true)
eq("hold: an automatic end from its first lift", L.needs_hold(0, true, true), true)
eq("quick: an automatic end when holdAuto is off", L.needs_hold(0, true, false), false)
eq("hold: an automatic end from the third lift even then", L.needs_hold(L.QUICK_LIFTS, true, false), true)
eq("tap: a number key still down after the lift is eaten",
   L.tap_action(false, true, true, false), "swallow")
eq("hold: first lift", L.hold_seconds(0), 5)
eq("hold: no count yet", L.hold_seconds(nil), 5)
eq("hold: second lift", L.hold_seconds(1), 10)
eq("hold: third lift", L.hold_seconds(2), 15)
eq("hold: capped", L.hold_seconds(20), L.MAX_HOLD_SECONDS)
eq("hold: a new press starts it", L.starts_hold(false, false), true)
eq("hold: the press that brought the questions does not", L.starts_hold(false, true), false)
eq("hold: not twice at once", L.starts_hold(true, false), false)
local function typeWord(keys)
   local n = 0
   for k in keys:gmatch(".") do n = L.emergency_step(n, k) end
   return n
end
eq("emergency: the word", typeWord("exit"), #L.EMERGENCY_WORD)
eq("emergency: a slip starts again", typeWord("exxit"), 0)
eq("emergency: a restart on the first letter", typeWord("exeexit"), #L.EMERGENCY_WORD)
eq("emergency: half way", typeWord("ex"), 2)
eq("first hold asks", L.after_hold(false), "ask")
eq("hold while asking lifts", L.after_hold(true), "lift")
eq("past: first minute", L.past(160, 101), "ちょうど今")
eq("past: minutes", L.past(100 + 27 * 60, 100), "過ぎて 27分")
eq("past: hours", L.past(100 + 65 * 60, 100), "過ぎて 1時間5分")

eq("no deadline", L.decide({}, 100, 0), nil)
eq("before deadline", L.decide({ deadline = 200 }, 100, 0), nil)
eq("deadline reached", L.decide({ deadline = 100 }, 100, 0), "show")
eq("already shown", L.decide({ deadline = 100, shown = true }, 150, 0), nil)
eq("snoozed", L.decide({ deadline = 100, snooze_until = 400 }, 300, 0), nil)
eq("snooze over", L.decide({ deadline = 100, snooze_until = 400 }, 400, 0), "show")
eq("walked away", L.decide({ deadline = 100, shown = true }, 1000, L.GONE_SECONDS), "clear")
eq("idle since before the deadline still shows", L.decide({ deadline = 1000 }, 1000, L.GONE_SECONDS), "show")
eq("next morning after the lid was closed",
   L.decide({ deadline = 100, shown = true }, 100 + L.STALE_SECONDS, 0), "clear")
eq("deadline moved later while shown", L.decide({ deadline = 500, shown = true }, 100, 0), "hide")

local TZ = 9 * 3600
-- 2026-11-22 00:00 in a UTC+9 zone: midnight UTC of that date, less nine hours
local now = 1795305600 - TZ
local nine = L.parse_time("09:00", now, TZ)
eq("09:00 today", nine - now, 9 * 3600)
eq("0900 form", L.parse_time("0900", now, TZ), nine)
eq("past time is tomorrow", L.parse_time("00:00", now + 60, TZ) - now, 86400)
eq("bad hour", L.parse_time("25:00", now, TZ), nil)
eq("junk", L.parse_time("soon", now, TZ), nil)

local sl = L.slots(nine + 7 * 60, TZ, 3) -- 09:07
eq("first slot 09:30", sl[1] - nine, 30 * 60)
eq("slots every 30 min", sl[3] - sl[1], 3600)
eq("too close skipped", L.slots(nine + 25 * 60, TZ, 1)[1] - nine, 3600) -- 09:25 -> 10:00
eq("on the mark", L.slots(nine, TZ, 1)[1] - nine, 30 * 60)
eq("left minutes", L.left(0, 7 * 60 + 30), "7分")
eq("left hours", L.left(0, 2 * 3600 + 5 * 60), "2時間5分")
eq("left whole hour", L.left(0, 3600), "1時間")
eq("left under a minute", L.left(0, 30), "1分未満")

local nine07 = nine + 7 * 60
local all = L.time_choices(nine07, TZ, "")
eq("picker starts at next 10-min mark 5+ min ahead", all[1] - nine, 20 * 60)
eq("picker spans 14 hours", #all, 83) -- 09:20 … 23:00
local function first(now, q) local r = L.time_choices(now, TZ, q); return r[1] and (r[1] - nine) end
eq("123 is 12:30 first", first(nine07, "123"), 3 * 3600 + 30 * 60)
eq("1245 off the mark", first(nine07, "12:45"), 3 * 3600 + 45 * 60)
eq("945 is 9:45", first(nine07, "945"), 45 * 60)
eq("10 late at night is tomorrow 10:00, not 1:00", first(nine + 13 * 3600, "10"), 25 * 3600)
eq("1:23 with a colon beats 12:3x", first(nine - 9 * 3600, "1:23"), -9 * 3600 + 83 * 60)
eq("a time just passed is not tomorrow", first(nine07, "0906"), nil)
eq("the time now is not offered", first(nine07, "0907"), nil)
eq("4 minutes ahead is not offered", first(nine07, "0911"), nil)
eq("at most PICK_MAX rows", #L.time_choices(nine07, TZ, "1"), L.PICK_MAX)

local evening = now + 22 * 3600 -- 22:00
eq("daily end: midnight tonight", L.daily_end(evening, TZ, "00:00") - evening, 2 * 3600)
eq("daily end: a removed end does not come back", L.daily_end(evening, TZ, "00:00", evening + 2 * 3600), nil)
eq("daily end: not more than 14 hours ahead", L.daily_end(now + 9 * 3600, TZ, "00:00"), nil) -- 09:00 -> 15 h
eq("daily end: junk", L.daily_end(evening, TZ, "soon"), nil)
-- evening is Sunday 22:00; the next day is Monday
local monAfternoon = now + 86400 + 15 * 3600 -- Monday 15:00
local two = "weekday 19:45\ndaily 23:45"
eq("ends: the weekday end first on a weekday", L.daily_ends(monAfternoon, TZ, two) - monAfternoon, 4 * 3600 + 45 * 60)
eq("ends: then the night end", L.daily_ends(monAfternoon + 5 * 3600, TZ, two) - monAfternoon, 8 * 3600 + 45 * 60)
eq("ends: no weekday end on Sunday", L.daily_ends(now + 15 * 3600, TZ, two) - (now + 15 * 3600), 8 * 3600 + 45 * 60)
eq("one night end every day", L.daily_ends(evening, TZ, "daily 23:45") - evening, 3600 + 45 * 60)
eq("no weekday line, no weekday end", L.daily_ends(monAfternoon, TZ, "daily 23:45") - monAfternoon, 8 * 3600 + 45 * 60)
eq("an empty file turns the ends off", L.daily_ends(evening, TZ, ""), nil)
eq("ends: bare time is daily", L.daily_ends(evening, TZ, "00:00") - evening, 2 * 3600)
eq("ends: removed end skipped, next one used",
   L.daily_ends(monAfternoon, TZ, two, monAfternoon + 4 * 3600 + 45 * 60) - monAfternoon, 8 * 3600 + 45 * 60)
eq("ends: empty", L.daily_ends(evening, TZ, ""), nil)

-- pause and resume
local T0 = 1000000
eq("pause: a chosen end still to come", L.can_pause({ deadline = T0 + 600 }, T0), true)
eq("pause: not an automatic end", L.can_pause({ deadline = T0 + 600, from = "daily" }, T0), false)
eq("pause: not once it came", L.can_pause({ deadline = T0 - 1 }, T0), false)
eq("pause: not while shown", L.can_pause({ deadline = T0 + 600, shown = true }, T0), false)
eq("pause: nothing set", L.can_pause({}, T0), false)
eq("resume: no end set -> now + left", L.resume_plan({}, T0, 360), T0 + 360)
eq("resume: a later automatic end is replaced",
   L.resume_plan({ deadline = T0 + 3600, from = "daily" }, T0, 360), T0 + 360)
eq("resume: a sooner automatic end is replaced too, as a chosen time would",
   L.resume_plan({ deadline = T0 + 60, from = "daily" }, T0, 360), T0 + 360)
eq("resume: waits while an end has come (up or snoozed)",
   L.resume_plan({ deadline = T0 - 60, from = "daily" }, T0, 360), "wait")

-- the menu bar's remaining-time bar
eq("bar: full at the start", L.bar(T0, T0, T0 + 600, 6), "▰▰▰▰▰▰")
eq("bar: half way", L.bar(T0 + 300, T0, T0 + 600, 6), "▰▰▰▱▱▱")
eq("bar: a little left still shows one cell", L.bar(T0 + 590, T0, T0 + 600, 6), "▰▱▱▱▱▱")
eq("bar: none when the end has come", L.bar(T0 + 600, T0, T0 + 600, 6), nil)
eq("bar: none without a start", L.bar(T0, nil, T0 + 600, 6), nil)
eq("bar: a start after now counts as now", L.bar(T0, T0 + 60, T0 + 600, 6), "▰▰▰▰▰▰")

-- the menu bar's countdown, to the second
eq("countdown: minutes and seconds", L.countdown(T0, T0 + 754), "12:34")
eq("countdown: seconds keep their zero", L.countdown(T0, T0 + 65), "1:05")
eq("countdown: under a minute", L.countdown(T0, T0 + 9), "0:09")
eq("countdown: an hour or more shows hours", L.countdown(T0, T0 + 3723), "1:02:03")
eq("countdown: never below zero", L.countdown(T0 + 5, T0), "0:00")

-- after the hold lifts the curtain, the Esc still held must not reach the app in front
eq("tap: curtain up swallows", L.tap_action(true, false, true, false), "swallow")
eq("tap: still held after the lift is swallowed", L.tap_action(false, true, true, false), "swallow")
eq("tap: the release after the lift is swallowed, then the tap stops",
   L.tap_action(false, true, true, true), "swallow_stop")
eq("tap: other keys after the lift pass", L.tap_action(false, true, false, false), "pass")
eq("tap: nothing held, nothing swallowed", L.tap_action(false, false, true, true), "pass")

-- the ring shown while Esc is held: the share of the hold still to go, and whole seconds left
local f, n = L.hold_left(0, 5); eq("hold: full ring at the press", f, 1); eq("hold: all seconds left", n, 5)
f, n = L.hold_left(2.5, 5); eq("hold: half the ring half way", f, 0.5); eq("hold: seconds round up", n, 3)
f, n = L.hold_left(4.99, 5); eq("hold: one second shown until the end", n, 1)
f, n = L.hold_left(6, 5); eq("hold: ring never below empty", f, 0); eq("hold: seconds never below zero", n, 0)

-- focus: the apps a request keeps in the light, and when a running focus ends
eq("focus apps: trimmed, non-strings and blanks dropped",
   table.concat(L.focus_apps({ apps = { " Google Chrome ", "Code", 3, "" } }), "|"), "Google Chrome|Code")
eq("focus apps: none listed", #L.focus_apps({ by = "x" }), 0)
eq("focus apps: not a table", #L.focus_apps(nil), 0)
eq("focus apps: a name too long is dropped", #L.focus_apps({ apps = { string.rep("a", 65) } }), 0)
local many = {}
for i = 1, 20 do many[i] = "app" .. i end
eq("focus apps: capped", #L.focus_apps({ apps = many }), L.FOCUS_MAX_APPS)
eq("focus: ends under the curtain", L.focus_should_end(100, 100, true, 50), "curtain")
eq("focus: ends at its end even when the curtain could not show", L.focus_should_end(100, 100, false, 100), "time")
eq("focus: ends when the end moves", L.focus_should_end(100, 200, false, 50), "moved")
eq("focus: ends when the end goes", L.focus_should_end(100, nil, false, 50), "moved")
eq("focus: goes on", L.focus_should_end(100, 100, false, 99), nil)
local function cuts(wins)
   local out = {}
   for _, c in ipairs(L.focus_cuts(wins)) do out[#out + 1] = (c.clear and "c" or "d") .. c.frame end
   return table.concat(out, " ")
end
eq("cuts: a window over the kept one is darkened again, after it",
   cuts({ { kept = false, frame = "slack" }, { kept = true, frame = "code" }, { kept = false, frame = "mail" } }),
   "ccode dslack")
eq("cuts: kept windows in back-to-front order",
   cuts({ { kept = true, frame = "a" }, { kept = true, frame = "b" } }), "cb ca")
eq("cuts: nothing kept on screen", cuts({ { kept = false, frame = "x" } }), "")
local scr = { x = 1440, y = 0, w = 1000, h = 800 }
local o = L.clip_local({ x = 1400, y = -10, w = 200, h = 100 }, scr)
eq("clip: to the screen, in its own coordinates", o and (o.x .. "," .. o.y .. "," .. o.w .. "," .. o.h), "0,0,160,90")
eq("clip: a window on another screen", L.clip_local({ x = 0, y = 0, w = 100, h = 100 }, scr), nil)
eq("clip: touching the edge only", L.clip_local({ x = 1340, y = 0, w = 100, h = 100 }, scr), nil)

local function mins(q) return table.concat(L.minute_choices(q), ",") end
eq("minutes: the empty picker leads with the short ones", mins(""), "2,5,10,15,25")
eq("minutes: typed digits are minutes", mins("25"), "25")
eq("minutes: up to three hours", mins("180"), "180")
eq("minutes: past three hours digits are a time", mins("945"), "")
eq("minutes: four digits are a time", mins("1230"), "")
eq("minutes: a time with a colon is never minutes", mins("1:23"), "")
eq("minutes: zero is not an end", mins("0"), "")

-- the hint beside the pointer near the end
eq("hint: not before the first mark", L.hint_due(121, {}), nil)
eq("hint: two minutes left", L.hint_due(120, {}), 120)
eq("hint: a few seconds late still shows", L.hint_due(110, {}), 120)
eq("hint: once per mark", L.hint_due(110, { [120] = true }), nil)
eq("hint: one minute left", L.hint_due(60, { [120] = true }), 60)
eq("hint: a mark long past is skipped", L.hint_due(90, {}), nil)
eq("hint: none at the end", L.hint_due(0, {}), nil)

local N = dofile("hammerspoon/nudge.lua")
local counts = N.parse("curtain.time\t3\nother\t12\n")
eq("nudge: parse", counts["curtain.time"], 3)
eq("nudge: format round-trips, sorted", N.format(counts), "curtain.time\t3\nother\t12\n")
eq("nudge: hint while the key is new", N.should_hint(nil), true)
eq("nudge: hint until the limit", N.should_hint(N.LIMIT - 1), true)
eq("nudge: no hint once the key is a habit", N.should_hint(N.LIMIT), false)
eq("nudge: text", N.hint_text("Caps Lock+T"), "次は Caps Lock+T")
eq("nudge: sits at the bottom edge, apart from the centred plain alerts", N.STYLE.atScreenEdge, 2)

-- The meter beside the pointer keeps up with a moving pointer without visible lag.
eq("meter: follows at 60 Hz or better", L.METER_FOLLOW_SECONDS ~= nil and L.METER_FOLLOW_SECONDS <= 1 / 60 + 1e-9, true)

-- Follow stats: only gaps inside one stretch of pointer motion count; a pause starts a new stretch.
local st = L.follow_new()
for _, t in ipairs({ 0, 0.016, 0.032, 0.100, 5.0, 5.016, 5.032 }) do L.follow_add(st, t) end
eq("follow: moves", st.moves, 7)
eq("follow: gaps", st.gaps, 5)
eq("follow: max gap ms", L.follow_line(st), "7回 平均 26ms 最大 68ms")
eq("follow: too few moves say nothing", L.follow_line(L.follow_new()), nil)

if fails > 0 then os.exit(1) end
print("ok")
