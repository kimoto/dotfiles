-- The Notices spoon's rules (hammerspoon/Spoons/Notices.spoon/logic.lua) in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/notices_logic_test.lua (test/notices.bats does).
local L = dofile("hammerspoon/Spoons/Notices.spoon/logic.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end
local function kinds(list)
   local t = {}
   for _, n in ipairs(list) do t[#t + 1] = n.kind end
   return table.concat(t, ",")
end

local NOW = 1000000
local function ev(id, title, offset, extra)
   local e = { id = id, title = title, start = NOW + offset }
   for k, v in pairs(extra or {}) do e[k] = v end
   return e
end

-- Urgent marks: by substring, either mark, nothing else.
eq("urgent: title", L.is_urgent("緊急の予定あり", nil), true)
eq("urgent: bracket prefix", L.is_urgent("【緊急】確認", nil), true)
eq("urgent: inside a longer title", L.is_urgent("[sync] 緊急の予定あり (1)", nil), true)
eq("urgent: ordinary meeting", L.is_urgent("週次の定例", nil), false)
eq("urgent: no title", L.is_urgent(nil, nil), false)
eq("urgent: own marks", L.is_urgent("URGENT x", { "URGENT" }), true)

-- Urgent: shown on first sight, then again at the start, never twice.
local fired = {}
local d = L.due({ ev("a", "緊急の予定あり", 600) }, NOW, fired)
eq("urgent first sight: count", #d, 1)
eq("urgent first sight: kind", kinds(d), "urgent")
fired[d[1].key] = NOW
eq("urgent: not twice", #L.due({ ev("a", "緊急の予定あり", 600) }, NOW + 20, fired), 0)
local at = L.due({ ev("a", "緊急の予定あり", 600) }, NOW + 600, fired)
eq("urgent at start: shown again", kinds(at), "urgent")
fired[at[1].key] = NOW + 600
eq("urgent at start: not twice", #L.due({ ev("a", "緊急の予定あり", 600) }, NOW + 620, fired), 0)
-- A sync that lands the event already past its start still shows it, once.
eq("urgent late sync", kinds(L.due({ ev("b", "緊急の予定あり", -120) }, NOW, {})), "urgent")
-- A reload after hours: old events are history.
eq("urgent stale", #L.due({ ev("c", "緊急の予定あり", -3600) }, NOW, {}), 0)
-- Far ahead is not news yet.
eq("urgent far ahead", #L.due({ ev("d", "緊急の予定あり", 3 * 3600) }, NOW, {}), 0)
-- The same id at another start (a moved event) is a new event.
eq("urgent moved", kinds(L.due({ ev("a", "緊急の予定あり", 900) }, NOW, { ["a@" .. (NOW + 600) .. ":seen"] = NOW })), "urgent")

-- Edge glow: only inside the last minute, once, for ordinary events.
eq("edge: 59s ahead", kinds(L.due({ ev("m", "定例", 59) }, NOW, {})), "edge")
eq("edge: 61s ahead", #L.due({ ev("m", "定例", 61) }, NOW, {}), 0)
eq("edge: already started", #L.due({ ev("m", "定例", -1) }, NOW, {}), 0)
eq("edge: not twice", #L.due({ ev("m", "定例", 30) }, NOW, { ["m@" .. (NOW + 30) .. ":edge"] = NOW }), 0)
eq("edge: an urgent event gets no glow", kinds(L.due({ ev("u", "【緊急】x", 30) }, NOW, {})), "urgent")

-- Events that never count.
eq("skip: all day", #L.due({ ev("m", "定例", 30, { allDay = true }) }, NOW, {}), 0)
eq("skip: declined", #L.due({ ev("m", "定例", 30, { declined = true }) }, NOW, {}), 0)
eq("skip: no start", #L.due({ { id = "m", title = "定例" } }, NOW, {}), 0)

-- Order: the one starting first comes first.
local two = L.due({ ev("x", "後", 50), ev("y", "先", 10) }, NOW, {})
eq("order", two[1].event.id, "y")

-- Memory of what was shown: round trip, and old keys leave.
local back = L.parse_fired(L.format_fired({ ["a@1:edge"] = 5, ["b@2:seen"] = 7 }))
eq("fired round trip a", back["a@1:edge"], 5)
eq("fired round trip b", back["b@2:seen"], 7)
eq("fired sorted", L.format_fired({ z = 1, a = 2 }), "a\t2\nz\t1\n")
local kept = L.prune({ old = NOW - L.KEEP - 1, new = NOW - 10 }, NOW)
eq("prune: old goes", kept.old, nil)
eq("prune: new stays", kept.new, NOW - 10)

-- Clock.
eq("clock: seconds", L.clock(5), "0:05")
eq("clock: minutes", L.clock(25 * 60), "25:00")
eq("clock: hours", L.clock(3725), "1:02:05")
eq("clock: never negative", L.clock(-3), "0:00")

-- Focus choices and the "next" line.
eq("focus: 25", L.focus_ok(25), true)
eq("focus: 240", L.focus_ok(240), false)
eq("focus: text", L.focus_ok("25"), false)
eq("next: first line", L.next_line("資料を送る\n二行目"), "資料を送る")
eq("next: blank", L.next_line("  \n"), nil)
eq("next: nil", L.next_line(nil), nil)
local long = L.next_line(string.rep("あ", 100))
eq("next: cut on a character", long, string.rep("あ", 26) .. "…")

if fails > 0 then os.exit(1) end
print("ok")
