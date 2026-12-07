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
         if M.is_urgent(ev.title, marks) then
            local seen, started = base .. ":seen", base .. ":start"
            if not fired[seen] and until_start <= M.URGENT_HORIZON and -until_start <= M.STALE then
               out[#out + 1] = { kind = "urgent", key = seen, event = ev }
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

-- Seconds left as "m:ss" (or "h:mm:ss" from an hour up), never negative.
function M.clock(seconds)
   seconds = math.max(0, math.floor(seconds + 0.5))
   local h, m, s = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60), seconds % 60
   if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
   return string.format("%d:%02d", m, s)
end

-- The focus timer's choices, in minutes: short enough to start without deciding, long enough to
-- finish a piece of work. Anything else is refused, so a typo cannot start a four-hour timer.
M.FOCUS_MINUTES = { 15, 25, 45 }

function M.focus_ok(minutes)
   for _, m in ipairs(M.FOCUS_MINUTES) do
      if m == minutes then return true end
   end
   return false
end

-- The first line of the "next thing" file, cut to something a banner can show; nil when empty.
M.NEXT_MAX = 80
function M.next_line(text)
   local line = (text or ""):match("^[^\r\n]*")
   line = line and line:gsub("^%s+", ""):gsub("%s+$", "") or ""
   if line == "" then return nil end
   if #line > M.NEXT_MAX then
      -- Cut on a character boundary: a UTF-8 continuation byte is 10xxxxxx.
      local cut = M.NEXT_MAX
      while cut > 0 and line:byte(cut + 1) and line:byte(cut + 1) >= 0x80 and line:byte(cut + 1) < 0xC0 do cut = cut - 1 end
      line = line:sub(1, cut) .. "…"
   end
   return line
end

return M
