-- The NtfyWatch spoon's rules (hammerspoon/Spoons/NtfyWatch.spoon/logic.lua) in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/ntfywatch_logic_test.lua (test/ntfywatch.bats does).
local L = dofile("hammerspoon/Spoons/NtfyWatch.spoon/logic.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

-- A stand-in for hs.json.decode: the test hands tables over directly.
local function dec(t) return function() return t end end
local function bad() error("not json") end

eq("level: max is urgent", L.level(5), "urgent")
eq("level: 4 is high", L.level(4), "high")
eq("level: default is normal", L.level(3), "normal")

local m = L.parse("x", dec({ event = "message", id = "a-1", title = "T", message = "M", priority = 5 }))
eq("parse: id", m.id, "a-1")
eq("parse: priority", m.priority, 5)
eq("parse: title falls back to the topic", L.parse("x", dec({ event = "message", id = "a", topic = "family" })).title, "family")
eq("parse: default priority", L.parse("x", dec({ event = "message", id = "a" })).priority, 3)
eq("parse: out of range priority", L.parse("x", dec({ event = "message", id = "a", priority = 9 })).priority, 3)
eq("parse: keepalive ignored", L.parse("x", dec({ event = "keepalive" })), nil)
eq("parse: open ignored", L.parse("x", dec({ event = "open", id = "a" })), nil)
eq("parse: no id ignored", L.parse("x", dec({ event = "message" })), nil)
eq("parse: odd id ignored", L.parse("x", dec({ event = "message", id = "a b;" })), nil)
eq("parse: broken line ignored", L.parse("x", bad), nil)
eq("parse: control chars are spaces", L.parse("x", dec({ event = "message", id = "a", message = "a\nb" })).message, "a b")
eq("parse: body is cut", #L.parse("x", dec({ event = "message", id = "a", message = string.rep("x", 999) })).message, L.MAX_BODY)

local seen = { ids = {}, order = {} }
eq("accept: first high", L.accept({ id = "a", priority = 4 }, seen, 4), true)
eq("accept: the same id again", L.accept({ id = "a", priority = 4 }, seen, 4), false)
eq("accept: below the minimum", L.accept({ id = "b", priority = 3 }, seen, 4), false)
for i = 1, L.SEEN_KEEP + 5 do L.accept({ id = "n" .. i, priority = 1 }, seen, 4) end
eq("accept: memory is bounded", #seen.order, L.SEEN_KEEP)
eq("accept: an old id is forgotten", seen.ids["a"], nil)

eq("backoff: first try at once", L.backoff(0), 0)
eq("backoff: first failure", L.backoff(1), 2)
eq("backoff: doubles", L.backoff(3), 8)
eq("backoff: capped", L.backoff(20), 60)

local out, rest = L.lines("par", "t1\nline2\nhal")
eq("lines: count", #out, 2)
eq("lines: joined across chunks", out[1], "part1")
eq("lines: rest kept", rest, "hal")

local cfg = L.curl_config("https://h.example/a,b/json", 'tk"x')
eq("curl_config: url", cfg:find('url = "https://h.example/a,b/json"', 1, true) ~= nil, true)
eq("curl_config: quote escaped", cfg:find('Bearer tk\\"x', 1, true) ~= nil, true)

if fails == 0 then print("ok") else os.exit(1) end
