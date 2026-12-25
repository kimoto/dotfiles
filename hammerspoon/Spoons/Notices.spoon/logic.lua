-- The Notices spoon's rules, kept free of hs.* so they run in plain LuaJIT (test/notices_logic_test.lua).
-- Which calendar events deserve which kind of notice, and when; init.lua only draws them.
local M = {}

-- A title that contains one of these is an urgent event: the owner made it so that this Mac shows it
-- full screen. Matching is by plain substring so a prefix or suffix added by a sync does not hide it.
M.URGENT_MARKS = { "緊急の予定あり", "【緊急】" }
-- The edge glow fires this many seconds before a start: long enough to finish a sentence, short
-- enough that "one minute left" is still true when it shows.
M.EDGE_LEAD = 60
-- An urgent event is shown the moment it is first seen if it starts within this many seconds
-- (a sync can land it minutes late, so "just created" cannot be told from "already old"), and once
-- more when it starts.
M.URGENT_HORIZON = 30 * 60
-- An event first seen this long after its start is history (a reload, a late sync), not news.
M.STALE = 5 * 60
-- Fired keys are remembered this long, past any event's start, then forgotten so the file stays small.
M.KEEP = 24 * 3600

function M.is_urgent(title, marks)
   if type(title) ~= "string" then return false end
   for _, m in ipairs(marks or M.URGENT_MARKS) do
      if title:find(m, 1, true) then return true end
   end
   return false
end

-- Events that never get a notice: all-day ones (nobody starts them), ones the owner declined, and
-- those without a usable start.
-- An urgent cover is for events the owner made or accepted: an invite from anyone else that lands on the
-- calendar by itself must not be able to cover the screen by its title alone.
function M.may_be_urgent(ev) return ev.mine == true end

function M.counts(ev)
   return type(ev) == "table" and type(ev.start) == "number" and ev.allDay ~= true and ev.declined ~= true
end

-- events: { { id, title, start, allDay, declined } }; fired: { [key] = time it was fired }.
-- Returns the notices to show now, [{ kind = "urgent"|"edge", key, event }], oldest start first.
-- The caller records each key in `fired` once shown, so a later poll does not show it twice.
function M.due(events, now, fired, marks)
   local out = {}
   for _, ev in ipairs(events or {}) do
      if M.counts(ev) then
         local base = tostring(ev.id) .. "@" .. ev.start
         local until_start = ev.start - now
         if M.is_urgent(ev.title, marks) and not M.may_be_urgent(ev) then
            -- Looks urgent but is not the owner's: no cover, and no glow either (it is not a meeting to attend).
            goto continue
         elseif M.is_urgent(ev.title, marks) then
            local seen, started = base .. ":seen", base .. ":start"
            if not fired[seen] and until_start <= M.URGENT_HORIZON and -until_start <= M.STALE then
               -- Already started when first seen (a late sync): that one cover is also the start's.
               out[#out + 1] = { kind = "urgent", key = seen, event = ev, also = until_start <= 0 and started or nil }
            elseif not fired[started] and until_start <= 0 and -until_start <= M.STALE then
               out[#out + 1] = { kind = "urgent", key = started, event = ev }
            end
         else
            local key = base .. ":edge"
            if not fired[key] and until_start > 0 and until_start <= M.EDGE_LEAD then
               out[#out + 1] = { kind = "edge", key = key, event = ev }
            end
         end
      end
      ::continue::
   end
   table.sort(out, function(a, b) return a.event.start < b.event.start end)
   return out
end

-- Keys older than KEEP, dropped; returns the kept table.
function M.prune(fired, now)
   local kept = {}
   for k, t in pairs(fired) do
      if now - t < M.KEEP then kept[k] = t end
   end
   return kept
end

-- "key<TAB>time" lines, sorted so the file does not churn when nothing changed.
function M.format_fired(fired)
   local keys = {}
   for k in pairs(fired) do keys[#keys + 1] = k end
   table.sort(keys)
   local lines = {}
   for _, k in ipairs(keys) do lines[#lines + 1] = k .. "\t" .. fired[k] .. "\n" end
   return table.concat(lines)
end

function M.parse_fired(text)
   local fired = {}
   for k, t in (text or ""):gmatch("([^\t\n]+)\t(%d+)") do fired[k] = tonumber(t) end
   return fired
end

-- The curtain log lines after which the next step is pointed out: the curtain went up (a break
-- ended) or the work was marked done.
M.AFTER_CURTAIN = { lift = true, ["done"] = true }
-- One pointer per this many seconds, so a curtain that lifts twice in a row does not nag.
M.AFTER_GAP = 5 * 60
-- The most that fits a banner or an arrow's label.
M.NEXT_MAX = 80

-- True when `mtime` is no more than `max` seconds before `now`.
function M.fresh(mtime, now, max) return type(mtime) == "number" and now - mtime <= max end

-- True when a pointer was shown less than AFTER_GAP ago.
function M.too_soon(last, now) return last ~= nil and now - last < M.AFTER_GAP end

function M.after_curtain(what) return M.AFTER_CURTAIN[what] == true end

-- The pointer and the morning card are seen by whoever is in the room, so a step about a present or a
-- surprise shows only PRIVATE_NOTE: a stand-in that still says something is waiting, where hiding the
-- title by hand left a banner nobody could read. Plain-text match, lower-cased, so "Xmas" counts too.
M.PRIVATE_WORDS = { "クリスマス", "プレゼント", "サンタ", "サプライズ", "誕生日", "贈り物", "ギフト",
   "xmas", "christmas", "gift", "present", "surprise", "birthday", "秘密", "内緒", "🤫" }
M.PRIVATE_NOTE = "（内緒の1件）"
function M.is_private(text)
   local low = (text or ""):lower()
   for _, w in ipairs(M.PRIVATE_WORDS) do
      if low:find(w, 1, true) then return true end
   end
   return false
end

-- text cut to at most max bytes, with "…" when cut. Cuts on a character boundary: a UTF-8
-- continuation byte is 10xxxxxx.
function M.cut(text, max)
   if #text <= max then return text end
   local cut = max
   while cut > 0 and text:byte(cut + 1) and text:byte(cut + 1) >= 0x80 and text:byte(cut + 1) < 0xC0 do
      cut = cut - 1
   end
   return text:sub(1, cut) .. "…"
end

-- The next-step file: line 1 is the step in words; an optional line `app=NAME` names the app whose
-- window the arrow points at. Returns { text, app } or nil when there is no step.
function M.next_step(text)
   local first, rest = (text or ""):match("^([^\r\n]*)[\r\n]*(.*)$")
   first = (first or ""):gsub("^%s+", ""):gsub("%s+$", "")
   if first == "" then return nil end
   if M.is_private(first) then first = M.PRIVATE_NOTE end
   first = M.cut(first, M.NEXT_MAX)
   local app = (rest or ""):match("^app=([^\r\n]+)")
   if app then app = app:gsub("^%s+", ""):gsub("%s+$", "") end
   return { text = first, app = (app and app ~= "") and app or nil }
end

-- The curtain's own next-task file is one JSON object ({title, why, ...}); init.lua decodes it and
-- this keeps the same rules as the plain file: a title, cut to fit. nil without a usable title.
function M.step_from_object(obj)
   if type(obj) ~= "table" or type(obj.title) ~= "string" then return nil end
   return M.next_step(obj.title)
end

-- ===== Morning card and pending badge: both read small files another job writes =====

-- A file older than this is not today's: the morning card and the badge hide rather than show
-- yesterday's news as current.
M.FRESH_SECONDS = 12 * 3600
-- The curtain's own next-task file stays valid this long (its plan is rebuilt each morning).
M.NEXT_FILE_SECONDS = 18 * 3600

local function day(t) return os.date("%Y-%m-%d", t) end

-- The first wake of a day shows the morning card, once. text is the `today` file (its lines, in
-- order, are the card); mtime its modification time; shown the day it was last shown ("YYYY-MM-DD" or nil).
-- Returns the card text, or nil when it is not due.
function M.morning_card(text, mtime, now, shown)
   if type(text) ~= "string" or type(mtime) ~= "number" then return nil end
   if day(mtime) ~= day(now) or shown == day(now) then return nil end
   local lines = {}
   for raw in text:gmatch("[^\r\n]+") do
      -- A new name: Lua 5.5 makes a loop variable read-only.
      local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
      if line ~= "" then lines[#lines + 1] = M.is_private(line) and M.PRIVATE_NOTE or line end
      if #lines == 4 then break end
   end
   if #lines == 0 then return nil end
   return table.concat(lines, "\n")
end

-- The curtain's next-task object also carries a waiting-card count and a title, so a day with no `today`
-- file still has a morning card: its lines are the task and the count. nil when it holds neither.
function M.card_from_object(obj)
   if type(obj) ~= "table" then return nil end
   local lines = {}
   if M.step_from_object(obj) then
      local minutes = tonumber(obj.minutes)
      local step = M.step_from_object(obj)
      lines[#lines + 1] = "急ぎ: " .. step.text .. (minutes and ("（" .. math.floor(minutes) .. "分）") or "")
   end
   local n = tonumber(obj.pending)
   if n and n >= 1 then lines[#lines + 1] = "判断待ち " .. math.floor(math.min(n, 99)) .. " 件" end
   if #lines == 0 then return nil end
   return table.concat(lines, "\n")
end

-- The number of decision cards waiting for an answer, from the `pending` file's first line; nil
-- (no badge) when it is missing, stale, not a whole number, or zero.
function M.pending_count(text, mtime, now)
   if type(text) ~= "string" or type(mtime) ~= "number" then return nil end
   if now - mtime > M.FRESH_SECONDS then return nil end
   local n = tonumber(text:match("^%s*(%d+)%s*$") or text:match("^%s*(%d+)%s*\n"))
   if not n or n <= 0 then return nil end
   return math.min(n, 99)
end

-- ===== Edge glow caption =====

-- More than this many lines would cover the work the glow is meant to leave alone.
M.CAPTION_LINES = 3
-- About 20 Japanese characters, which fit one line of the box on a laptop screen.
M.CAPTION_TITLE_MAX = 60

local function one_line(text)
   if type(text) ~= "string" then return "" end
   return (text:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- The events a caption shows: those already on it that have not started yet, then the new ones, each
-- event once. A glow that comes while the last caption is still up replaces it, so the two never overlap.
function M.caption_events(shown, new, now)
   local out, seen = {}, {}
   local function add(ev)
      if type(ev) ~= "table" or type(ev.start) ~= "number" then return end
      local key = tostring(ev.id) .. "@" .. ev.start
      if seen[key] then return end
      seen[key] = true
      out[#out + 1] = ev
   end
   for _, ev in ipairs(shown or {}) do
      if type(ev) == "table" and type(ev.start) == "number" and ev.start > now then add(ev) end
   end
   for _, ev in ipairs(new or {}) do add(ev) end
   return out
end

-- The caption for the events whose glow is due: one "HH:MM title" line each, soonest first, at most
-- CAPTION_LINES (the rest as a count). Others can see the screen, so a private title shows only
-- PRIVATE_NOTE, as next_step does. nil when no event has a start.
function M.edge_caption(events)
   local list = {}
   for _, ev in ipairs(events or {}) do
      if type(ev) == "table" and type(ev.start) == "number" then list[#list + 1] = ev end
   end
   if #list == 0 then return nil end
   table.sort(list, function(a, b) return a.start < b.start end)
   local lines = {}
   for i, ev in ipairs(list) do
      if i > M.CAPTION_LINES then
         lines[#lines + 1] = "ほか " .. (#list - M.CAPTION_LINES) .. " 件"
         break
      end
      local title = one_line(ev.title)
      if title == "" then title = "（題なし）" end
      if M.is_private(title) then title = M.PRIVATE_NOTE end
      lines[#lines + 1] = os.date("%H:%M", ev.start) .. "  " .. M.cut(title, M.CAPTION_TITLE_MAX)
   end
   return table.concat(lines, "\n")
end

return M
