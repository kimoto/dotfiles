-- ⌃1..⌃3 bring an app forward (starting it if needed) and hide it on a second press, and say when an app
-- the key opens came forward some other way, so the key gets used rather than forgotten.
--
-- Use from hammerspoon/init.lua:
--   require("app_toggle").setup()
-- Each press that opens an app is left in the global appToggleHotkey = { bundleID = …, at = seconds },
-- so anything else in this Hammerspoon (a usage log, say) can tell an app opened by key from one opened
-- by ⌘Tab or the Dock without watching the keyboard. Hotkeys need no Input Monitoring; a key tap would.
local M = {}

-- Raycast takes a key first when it has a hotkey on it too (KEYBINDINGS.md, Launcher), and then the
-- binding here never fires. sure = no other launcher holds the key, so a hint is safe from the start;
-- for the others a hint waits until a press here has been seen, or "next time ⌃1" would show to someone
-- who just pressed ⌃1 through Raycast.
M.APPS = {
   { key = "1", bundleID = "com.google.Chrome", label = "⌃1", sure = false },
   { key = "2", bundleID = "com.mitchellh.ghostty", label = "⌃2", sure = false },
   { key = "3", bundleID = "com.anthropic.claudefordesktop", label = "⌃3", sure = true },
}

-- The app comes forward within a moment of the press; a launch from cold can take a few seconds.
M.KEY_SECONDS = 5

-- With no window open, a hide would change nothing on screen, so open one.
function M.action(frontBundleID, frontHasWindow, bundleID)
   if frontBundleID == bundleID and frontHasWindow then return "hide" end
   return "open"
end

-- pressed: the last appToggleHotkey (or nil). True when this activation is that press's doing.
function M.by_key(bundleID, pressed, now)
   if not pressed or pressed.bundleID ~= bundleID then return false end
   local age = now - (pressed.at or 0)
   return age >= 0 and age <= M.KEY_SECONDS
end

function M.should_hint(app, seen_presses)
   return app.sure or (seen_presses or 0) > 0
end

function M.nudge_id(app) return "app_toggle." .. app.key end

local function logHint(app)
   local dir = os.getenv("HOME") .. "/.local/state/nudge"
   local f = io.open(dir .. "/hints.log", "a")
   if f then f:write(os.date("%Y-%m-%dT%H:%M:%S"), "\t", M.nudge_id(app), "\n"); f:close() end
end

function M.setup()
   local nudge = require("nudge")
   local track = require("usage_tsv").track
   local hintShown = track("nudge-hint", function() end)
   local byBundle = {}
   for _, app in ipairs(M.APPS) do
      byBundle[app.bundleID] = app
      -- hs.hotkey.bind, not a remap that is switched off in the terminal, so it works from Ghostty too.
      hs.hotkey.bind({ "ctrl" }, app.key, track("app-toggle-" .. app.key, function()
         local front = hs.application.frontmostApplication()
         local frontID = front and front:bundleID()
         if M.action(frontID, front and front:mainWindow() ~= nil, app.bundleID) == "hide" then
            front:hide()
            return
         end
         appToggleHotkey = { bundleID = app.bundleID, at = hs.timer.secondsSinceEpoch() }
         nudge.fast(M.nudge_id(app))
         if not hs.application.launchOrFocusByBundleID(app.bundleID) then
            hs.alert.show("App not found: " .. app.bundleID)
         end
      end))
   end
   -- A global: a local watcher would be garbage-collected and silently stop.
   appToggleWatcher = hs.application.watcher.new(function(_, event, appObj)
      if event ~= hs.application.watcher.activated or not appObj then return end
      local app = byBundle[appObj:bundleID() or ""]
      if not app or M.by_key(app.bundleID, appToggleHotkey, hs.timer.secondsSinceEpoch()) then return end
      if M.should_hint(app, nudge.count(M.nudge_id(app))) and nudge.slow(M.nudge_id(app), app.label) then
         logHint(app)
         hintShown()
      end
   end)
   appToggleWatcher:start()
end

return M
