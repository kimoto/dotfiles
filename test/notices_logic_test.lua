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
   -- Mine unless a test says otherwise: urgent covers are only for the owner's own events.
   local e = { id = id, title = title, start = NOW + offset, mine = true }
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
local late = L.due({ ev("b", "緊急の予定あり", -120) }, NOW, {})
eq("urgent late sync", kinds(late), "urgent")
-- Shown once for both the sighting and the start: the next poll must not cover the screen again.
local firedLate = { [late[1].key] = NOW }
firedLate[late[1].also] = NOW
eq("urgent late sync: not shown twice", #L.due({ ev("b", "緊急の予定あり", -120) }, NOW + 20, firedLate), 0)
eq("urgent late sync: carries the start key", late[1].also ~= nil, true)
eq("urgent early sight: no start key", L.due({ ev("a", "緊急の予定あり", 600) }, NOW, {})[1].also, nil)
-- A reload after hours: old events are history.
eq("urgent stale", #L.due({ ev("c", "緊急の予定あり", -3600) }, NOW, {}), 0)
-- Far ahead is not news yet.
eq("urgent far ahead", #L.due({ ev("d", "緊急の予定あり", 3 * 3600) }, NOW, {}), 0)
-- The same id at another start (a moved event) is a new event.
eq("urgent moved", kinds(L.due({ ev("a", "緊急の予定あり", 900) }, NOW, { ["a@" .. (NOW + 600) .. ":seen"] = NOW })), "urgent")

-- Someone else's invite with an urgent-looking title gets nothing: no cover, no glow.
eq("urgent title from others: no cover", #L.due({ ev("o", "緊急の予定あり", 300, { mine = false }) }, NOW, {}), 0)
eq("urgent title from others: no glow", #L.due({ ev("o", "【緊急】x", 30, { mine = false }) }, NOW, {}), 0)

-- Windows: just inside and just outside the stale and horizon limits, and the exact start.
eq("urgent: at the horizon", #L.due({ ev("h", "緊急の予定あり", L.URGENT_HORIZON) }, NOW, {}), 1)
eq("urgent: past the horizon", #L.due({ ev("h", "緊急の予定あり", L.URGENT_HORIZON + 1) }, NOW, {}), 0)
eq("urgent: at the stale limit", #L.due({ ev("s", "緊急の予定あり", -L.STALE) }, NOW, {}), 1)
eq("urgent: past the stale limit", #L.due({ ev("s", "緊急の予定あり", -L.STALE - 1) }, NOW, {}), 0)
eq("urgent: seen early, start long past: no second cover",
   #L.due({ ev("p", "緊急の予定あり", -L.STALE - 1) }, NOW, { ["p@" .. (NOW - L.STALE - 1) .. ":seen"] = NOW }), 0)
eq("edge: at the exact start", #L.due({ ev("z", "定例", 0) }, NOW, {}), 0)
eq("edge: at the lead limit", #L.due({ ev("z", "定例", L.EDGE_LEAD) }, NOW, {}), 1)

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

-- After the curtain: only a lift or a done points at the next step.
eq("after curtain: lift", L.after_curtain("lift"), true)
eq("after curtain: done", L.after_curtain("done"), true)
eq("after curtain: other lines", L.after_curtain("ask"), false)
eq("after curtain: nil", L.after_curtain(nil), false)

-- The next-step file.
eq("step: text", L.next_step("資料を送る\n").text, "資料を送る")
eq("step: no app", L.next_step("資料を送る\n").app, nil)
eq("step: app line", L.next_step("資料を送る\napp=Safari\n").app, "Safari")
eq("step: blank app", L.next_step("資料\napp=  \n").app, nil)
eq("step: blank", L.next_step("  \n"), nil)
eq("step: nil", L.next_step(nil), nil)
eq("step: cut on a character", L.next_step(string.rep("あ", 100)).text, string.rep("あ", 26) .. "…")

local T = os.time({ year = 2026, month = 12, day = 8, hour = 7 })
local Y = T - 24 * 3600
-- Whitespace around lines and around the app name goes.
eq("morning: trims lines", L.morning_card("  a  \n  b\n", T - 600, T, nil), "a\nb")
eq("step: trims the app", L.next_step("x\napp=  Safari \n").app, "Safari")

-- Pointer pacing and file freshness.
eq("too soon: first time", L.too_soon(nil, NOW), false)
eq("too soon: a minute later", L.too_soon(NOW - 60, NOW), true)
eq("too soon: after the gap", L.too_soon(NOW - L.AFTER_GAP, NOW), false)
eq("fresh: inside", L.fresh(NOW - 10, NOW, 60), true)
eq("fresh: outside", L.fresh(NOW - 61, NOW, 60), false)
eq("fresh: no time", L.fresh(nil, NOW, 60), false)

-- Morning card: today's file, once a day.
eq("morning: due", L.morning_card("first line\nsecond line\n", T - 600, T, nil), "first line\nsecond line")
eq("morning: already shown today", L.morning_card("a\n", T - 600, T, os.date("%Y-%m-%d", T)), nil)
eq("morning: shown yesterday", L.morning_card("a\n", T - 600, T, os.date("%Y-%m-%d", Y)), "a")
eq("morning: yesterday's file", L.morning_card("a\n", Y, T, nil), nil)
eq("morning: empty", L.morning_card(" \n\n", T - 600, T, nil), nil)
eq("morning: no file", L.morning_card(nil, nil, T, nil), nil)
eq("morning: at most 4 lines", L.morning_card("1\n2\n3\n4\n5\n", T - 600, T, nil), "1\n2\n3\n4")

-- Pending badge: a fresh whole number above zero.
eq("pending: 3", L.pending_count("3\n", T - 60, T), 3)
eq("pending: zero", L.pending_count("0\n", T - 60, T), nil)
eq("pending: stale", L.pending_count("3\n", T - L.FRESH_SECONDS - 1, T), nil)
eq("pending: not a number", L.pending_count("three", T - 60, T), nil)
eq("pending: first line of several", L.pending_count("3\nnote", T - 60, T), 3)
eq("pending: words after the number", L.pending_count("3 items", T - 60, T), nil)
eq("pending: capped", L.pending_count("500", T - 60, T), 99)
eq("pending: missing", L.pending_count(nil, nil, T), nil)

eq("object step: title", L.step_from_object({ title = "do the thing", why = "x" }).text, "do the thing")
eq("object step: no title", L.step_from_object({ why = "x" }), nil)
-- A present or a surprise is shown to the room only as a stand-in, never as its title.
eq("private: present title is masked", L.step_from_object({ title = "クリスマスの買い物" }).text, L.PRIVATE_NOTE)
eq("private: plain file is masked", L.next_step("Buy a birthday gift\napp=Safari\n").text, L.PRIVATE_NOTE)
eq("private: case does not hide it", L.next_step("XMAS order").text, L.PRIVATE_NOTE)
eq("private: morning card too", L.card_from_object({ title = "Wrap a present", minutes = 15 }),
   "急ぎ: " .. L.PRIVATE_NOTE .. "（15分）")
eq("private: ordinary title stays", L.next_step("資料を送る").text, "資料を送る")
eq("object step: not a table", L.step_from_object("x"), nil)

-- Card from the curtain's next-task object: the task and the waiting-card count.
eq("object card: task and count", L.card_from_object({ title = "pay the bill", minutes = 4, pending = 3 }),
   "急ぎ: pay the bill（4分）\n判断待ち 3 件")
eq("object card: count only", L.card_from_object({ made_at = "x", pending = 2 }), "判断待ち 2 件")
eq("object card: task only", L.card_from_object({ title = "a", minutes = 1 }), "急ぎ: a（1分）")
eq("object card: nothing", L.card_from_object({ made_at = "x" }), nil)
eq("object card: zero count", L.card_from_object({ made_at = "x", pending = 0 }), nil)
eq("object card: not a table", L.card_from_object(nil), nil)

-- Edge caption: why the glow came, in start order, private titles hidden, long ones cut.
local function hm(offset) return os.date("%H:%M", NOW + offset) end
eq("caption: one event", L.edge_caption({ ev("m", "定例", 30) }), hm(30) .. "  定例")
eq("caption: soonest first", L.edge_caption({ ev("b", "後", 50), ev("a", "先", 20) }),
   hm(20) .. "  先\n" .. hm(50) .. "  後")
eq("caption: private title hidden", L.edge_caption({ ev("p", "秘密の件", 30) }), hm(30) .. "  " .. L.PRIVATE_NOTE)
eq("caption: no title", L.edge_caption({ ev("n", "", 30) }), hm(30) .. "  （題なし）")
eq("caption: newlines folded", L.edge_caption({ ev("n", " 一行目\n二行目 ", 30) }), hm(30) .. "  一行目 二行目")
local long = string.rep("あ", 40)
eq("caption: long title cut", L.edge_caption({ ev("l", long, 30) }), hm(30) .. "  " .. string.rep("あ", 20) .. "…")
eq("caption: cut on a character boundary", L.cut("aあ", 2), "a…")
eq("caption: title not a string", L.edge_caption({ ev("n", 42, 30) }), hm(30) .. "  （題なし）")
eq("caption: title only spaces", L.edge_caption({ ev("n", "  \n ", 30) }), hm(30) .. "  （題なし）")
eq("caption: one without a start is left out", L.edge_caption({ { title = "x", start = "soon" }, ev("m", "定例", 30) }),
   hm(30) .. "  定例")
local many = {}
for i = 1, 5 do many[i] = ev("e" .. i, "件" .. i, 10 + i) end
local cap = L.edge_caption(many)
eq("caption: at most CAPTION_LINES and a count", select(2, cap:gsub("\n", "")) + 1, L.CAPTION_LINES + 1)
eq("caption: count of the rest", cap:match("[^\n]*$"), "ほか 2 件")
eq("caption: nothing to say", L.edge_caption({}), nil)
eq("caption: no start", L.edge_caption({ { title = "x" } }), nil)

-- A glow while the last caption is up: the events still ahead stay, each once, and the started ones go.
local shownCap = { ev("a", "先", 20), ev("s", "始まった", -5) }
local merged = L.caption_events(shownCap, { ev("b", "次", 40), ev("a", "先", 20) }, NOW)
local ids = {}
for _, e in ipairs(merged) do ids[#ids + 1] = e.id end
eq("caption events: kept, deduped, started dropped", table.concat(ids, ","), "a,b")
eq("caption events: nothing shown yet", #L.caption_events(nil, { ev("b", "次", 40) }, NOW), 1)

if fails > 0 then os.exit(1) end
print("ok")
