-- The NtfyWatch spoon's rules, kept free of hs.* so they run in plain LuaJIT (test/ntfywatch_logic_test.lua).
-- A line from an ntfy JSON stream is untrusted text: parse() turns it into a plain table or nothing.
local M = {}

-- Longest title and body shown. A notification is read at a glance; the rest is in the app.
M.MAX_TITLE = 80
M.MAX_BODY = 200
-- Ids remembered, so a message the server sends twice (after a reconnect) is shown once.
M.SEEN_KEEP = 200
-- Waits between reconnects: doubling from the first, never past the last, so a server that is down is
-- retried about once a minute and a blip is retried at once.
M.BACKOFF = { 2, 60 }

-- Names the levels a message can reach. urgent is ntfy's max (5), high is 4.
function M.level(priority)
   if priority >= 5 then return "urgent" end
   if priority >= 4 then return "high" end
   return "normal"
end

local function clean(s, max)
   s = tostring(s or ""):gsub("[%c]", " ")
   if #s > max then s = s:sub(1, max) end
   return s
end

-- A decoded stream object -> { id, title, message, priority }, or nil for anything that is not a
-- message to show (open and keepalive events, polls, a message with no id).
-- `decode` is the JSON decoder (hs.json.decode on a Mac).
function M.parse(line, decode)
   local ok, obj = pcall(decode, line)
   if not ok or type(obj) ~= "table" or obj.event ~= "message" then return nil end
   if type(obj.id) ~= "string" or not obj.id:match("^[%w_-]+$") then return nil end
   local priority = tonumber(obj.priority) or 3
   if priority < 1 or priority > 5 then priority = 3 end
   return {
      id = obj.id,
      title = clean(obj.title or obj.topic, M.MAX_TITLE),
      message = clean(obj.message, M.MAX_BODY),
      priority = priority,
   }
end

-- Whether a parsed message is shown: not seen before, and at least `minPriority`.
-- `seen` is a table the caller keeps ({ ids = set, order = list }); this records the id in it.
function M.accept(msg, seen, minPriority)
   if seen.ids[msg.id] then return false end
   seen.ids[msg.id] = true
   seen.order[#seen.order + 1] = msg.id
   while #seen.order > M.SEEN_KEEP do
      seen.ids[table.remove(seen.order, 1)] = nil
   end
   return msg.priority >= minPriority
end

-- Seconds to wait before the next reconnect after `failures` in a row (0 = first try).
function M.backoff(failures)
   if failures <= 0 then return 0 end
   local wait = M.BACKOFF[1] * 2 ^ (failures - 1)
   return math.min(wait, M.BACKOFF[2])
end

-- Splits what a process wrote into whole lines: returns the lines and the unfinished rest.
function M.lines(buffer, chunk)
   buffer = buffer .. chunk
   local out = {}
   while true do
      local i = buffer:find("\n", 1, true)
      if not i then break end
      out[#out + 1] = buffer:sub(1, i - 1)
      buffer = buffer:sub(i + 1)
   end
   return out, buffer
end

-- The curl config handed over on stdin, so the token is never in a command line or a file.
-- url is the full stream address; every value is quoted for curl's config syntax.
function M.curl_config(url, token)
   local function q(s) return '"' .. tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "") .. '"' end
   return "url = " .. q(url) .. "\nheader = " .. q("Authorization: Bearer " .. token) .. "\n"
end

return M
