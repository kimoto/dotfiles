-- Switches typing to English when the terminal comes forward: a command typed with the Japanese input
-- method still on has to be thrown away and typed again.
--
-- Use from hammerspoon/init.lua:
--   require("terminal_ascii").setup()
-- Only on coming forward: Japanese turned on inside the terminal stays on until then.
-- macOS keeps one input source for all apps, so leaving the terminal puts back the one it replaced.
local M = {}

M.TERMINAL = "com.mitchellh.ghostty"
M.ENGLISH = "com.apple.keylayout.ABC"

-- The Japanese input methods have an English mode of their own, named "….Roman".
function M.is_english(source)
   return source == M.ENGLISH or source:find("%.Roman$") ~= nil
end

function M.setup()
   local replaced
   -- Counts only the times it saved a key press.
   local switch = require("usage_tsv").track("terminal-ascii", function(source)
      replaced = source
      hs.keycodes.currentSourceID(M.ENGLISH)
   end)
   local function forward()
      local source = hs.keycodes.currentSourceID()
      if not M.is_english(source) then switch(source) end
   end
   local function left()
      -- Any other source was picked by hand in the terminal, so it stays.
      if replaced and hs.keycodes.currentSourceID() == M.ENGLISH then hs.keycodes.currentSourceID(replaced) end
      replaced = nil
   end
   local E = hs.application.watcher
   local actions = { [E.activated] = forward, [E.deactivated] = left, [E.terminated] = left }
   -- A global: a local watcher would be garbage-collected and silently stop.
   terminalAsciiWatcher = E.new(function(_, event, app)
      local action = actions[event]
      if action and app and app:bundleID() == M.TERMINAL then action() end
   end)
   terminalAsciiWatcher:start()
end

return M
