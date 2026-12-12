-- Teaches a new shortcut: when something with a key was done the slow way (the mouse, a menu), it
-- shows that key for a moment, until the key itself has been used often enough to be a habit.
-- A key nobody remembers goes unused, and "remember the key" is a resolution that does not hold,
-- so the reminder comes at the moment the slow way is taken, and stops on its own.
--
-- Use from any config or Spoon:
--   local nudge = require("nudge")
--   nudge.fast("curtain.time")                      -- the key (or its link) was used
--   nudge.slow("curtain.time", "Caps Lock+T")       -- the same thing was done by mouse
-- Counts live in ~/.local/state/nudge/counts.tsv, one "id<TAB>count" line per shortcut.
local M = {}

-- Five uses by key, then the hint stops: enough to start the habit, few enough not to nag.
M.LIMIT = 5
-- Long enough to read a key name, short enough not to sit over the work.
M.SECONDS = 2

M.dir = (os.getenv("HOME") or ".") .. "/.local/state/nudge"

function M.parse(text)
   local counts = {}
   for id, n in (text or ""):gmatch("([^\t\n]+)\t(%d+)") do counts[id] = tonumber(n) end
   return counts
end

-- Sorted by id, so the file does not churn when nothing changed.
function M.format(counts)
   local ids = {}
   for id in pairs(counts) do ids[#ids + 1] = id end
   table.sort(ids)
   local lines = {}
   for _, id in ipairs(ids) do lines[#lines + 1] = id .. "\t" .. counts[id] .. "\n" end
   return table.concat(lines)
end

function M.should_hint(fast_uses, limit)
   return (fast_uses or 0) < (limit or M.LIMIT)
end

function M.hint_text(key) return "次は " .. key end

-- A hint drawn like the plain centred alerts reads as "config reloaded" and is skimmed past, so it
-- gets its own look: small, low on the screen, and coloured like a key cap.
M.STYLE = {
   atScreenEdge = 2,
   textSize = 22,
   radius = 10,
   padding = 14,
   strokeWidth = 2,
   strokeColor = { white = 1, alpha = 0.9 },
   fillColor = { red = 0.12, green = 0.32, blue = 0.62, alpha = 0.92 },
   textColor = { white = 1, alpha = 1 },
   fadeInDuration = 0.1,
}

local function file() return M.dir .. "/counts.tsv" end

local function load()
   local f = io.open(file(), "r")
   if not f then return {} end
   local text = f:read("*a")
   f:close()
   return M.parse(text)
end

-- A state file that cannot be written only means the hint goes on showing; it never stops the caller.
local function save(counts)
   if hs and hs.fs then
      local p = ""
      for part in M.dir:gmatch("[^/]+") do p = p .. "/" .. part; hs.fs.mkdir(p) end
   end
   local f = io.open(file(), "w")
   if f then f:write(M.format(counts)); f:close() end
end

-- How often the key itself has been used.
function M.count(id) return load()[id] or 0 end

function M.fast(id)
   local counts = load()
   counts[id] = (counts[id] or 0) + 1
   save(counts)
end

-- Returns true when the hint was shown, so a caller can log it and see whether hints still show.
function M.slow(id, key, limit)
   if not M.should_hint(load()[id], limit) then return false end
   if hs and hs.alert then hs.alert.show(M.hint_text(key), M.STYLE, hs.screen.mainScreen(), M.SECONDS) end
   return true
end

return M
