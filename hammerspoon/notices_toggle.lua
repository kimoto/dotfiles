-- Turns the Notices spoon on from a menu-bar button, so enabling it needs no hand edit of a local file.
-- Off is the default: a calendar reader that runs all day should start only after a click.
--
-- Use from hammerspoon/init.lua, after ~/.hammerspoon.local (which may have started Notices itself):
--   require("notices_toggle").setup()
-- Started this way, Notices runs without the curtain and guide links; to get those, start the spoon in
-- ~/.hammerspoon.local instead, which this module then leaves alone.
local M = {}

-- A start by ~/.hammerspoon.local wins: a second start would draw every notice twice.
function M.plan(flagExists, running)
   if running then return "none" end
   return flagExists and "start" or "offer"
end

local function flagPath(notices) return notices.stateDir .. "/enabled" end

-- Writes or removes the flag, then reloads; a failed write says so, so the button never fails silently.
local function setFlag(notices, on)
   local path = flagPath(notices)
   local ok
   if on then
      hs.fs.mkdir(notices.stateDir)
      local f = io.open(path, "w")
      ok = f ~= nil
      if f then f:close() end
   else
      ok = os.remove(path) or hs.fs.attributes(path) == nil
   end
   if not ok then hs.alert.show("Notices: " .. path .. " を書けませんでした", 6) return end
   hs.reload()
end

function M.setup()
   local track = require("usage_tsv").track
   local notices = hs.loadSpoon("Notices")
   local plan = M.plan(hs.fs.attributes(flagPath(notices)) ~= nil, notices.bar ~= nil)
   if plan == "start" then
      local menu = notices.menu
      notices.menu = function(self)
         local items = menu(self)
         items[#items + 1] = { title = "-" }
         local off = track("notices-off", function() setFlag(self, false) end)
         items[#items + 1] = { title = "Notices を無効にする", fn = off }
         return items
      end
      notices:start()
   elseif plan == "offer" then
      -- A global: a local would be garbage-collected and the button would vanish.
      noticesOffBar = hs.menubar.new()
      noticesOffBar:setTitle("📅 off")
      noticesOffBar:setMenu({
         { title = "Notices を有効にする（カレンダーの許可を聞きます）", fn = track("notices-on", function() setFlag(notices, true) end) },
      })
   end
end

return M
