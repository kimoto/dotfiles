-- Caps Lock+X: a small Ghostty with a plain shell right by the mouse, the clipboard already typed in but
-- not run, for the one command someone asks you to paste. exit or ⌘W closes it.
-- A separate Ghostty process (open -n) with zsh, not the usual window: that one attaches tmux, and moving
-- or shrinking it would resize the session the big window shows.
local M = {}

M.MODS = { "ctrl", "alt", "cmd", "shift" } -- Caps Lock is the Hyper key
M.KEY = "x"
M.SIZE = { w = 760, h = 300 }
-- Below the pointer, clear of it, so the text under the pointer stays readable.
M.GAP = 24
-- A cold Ghostty start is about half a second; past this the window is left where Ghostty put it.
M.WAIT_SECONDS = 3
-- Past this the clipboard is something else (a script, a page), not one command to paste: a long paste in
-- a window this small was hard to check before pressing Enter.
M.MAX_PASTE = 300
-- Kept above other apps while it is open, so the command stays in view next to the page it came from.
-- Ghostty starts every window normal; this key, sent once to the new window, makes it float.
M.FLOAT_MODS = { "ctrl", "alt", "shift", "cmd" }
M.FLOAT_KEYBIND = "ctrl+alt+shift+super+f12"

-- mouse {x,y}; screen {x,y,w,h} the usable area; size {w,h}. A frame below the pointer, above it when
-- there is no room below, and always inside the screen.
function M.frame_near(mouse, screen, size)
   local x = mouse.x - size.w / 2
   local y = mouse.y + M.GAP
   if y + size.h > screen.y + screen.h then y = mouse.y - M.GAP - size.h end
   x = math.max(screen.x, math.min(x, screen.x + screen.w - size.w))
   y = math.max(screen.y, math.min(y, screen.y + screen.h - size.h))
   return { x = x, y = y, w = size.w, h = size.h }
end

function M.trimmed(text)
   return text:match("^%s*(.-)%s*$")
end

-- Only what looks like one command: a single line once the spaces around it are gone, with no control
-- character (a newline, or an escape that ends the shell's paste mode, could run it without Enter). Anything
-- else (several lines, a long text, nothing) opens an empty window, since a wrong guess is harder to undo.
-- ASCII control characters only: %c follows the locale and may take bytes of a UTF-8 character for one.
-- Hammerspoon's Lua counts characters with utf8; the plain LuaJIT the tests run in has no utf8 and counts bytes.
function M.should_paste(text)
   -- Bytes first: a huge clipboard is turned down before the trimming pattern walks it.
   if type(text) ~= "string" or #text > M.MAX_PASTE * 8 then return false end
   local line = M.trimmed(text)
   local length = (utf8 and utf8.len(line)) or #line
   return line ~= "" and not line:find("[%z\1-\31\127]") and length <= M.MAX_PASTE
end

-- What to paste once the window is ready: the checked line, or nil when the clipboard changed since the
-- press (what was copied meanwhile was never checked) or was not one command to begin with.
function M.paste_line(atPress, now)
   if now ~= atPress or not M.should_paste(atPress) then return nil end
   return M.trimmed(atPress)
end

local BUNDLE = "com.mitchellh.ghostty"

local function ghosttyPIDs()
   local pids = {}
   for _, app in ipairs(hs.application.applicationsForBundleID(BUNDLE)) do pids[app:pid()] = true end
   return pids
end

-- Only a process started after the press: a new window or tab in the usual Ghostty is never taken for it.
local function newGhosttyWindow(before)
   for _, app in ipairs(hs.application.applicationsForBundleID(BUNDLE)) do
      if not before[app:pid()] then
         for _, w in ipairs(app:allWindows()) do
            if w:id() then return w end
         end
      end
   end
end

-- One line per press, what happened and where, never the clipboard: whether the key earns its place.
local function logUse(result)
   local dir = os.getenv("HOME") .. "/.local/state/quickterm"
   hs.execute("/bin/mkdir -p '" .. dir .. "'")
   local f = io.open(dir .. "/uses.log", "a")
   if f then f:write(os.date("%Y-%m-%dT%H:%M:%S"), "\t", result, "\n"); f:close() end
end

function M.open()
   local mouse = hs.mouse.absolutePosition()
   local screen = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame()
   local target = M.frame_near(mouse, screen, M.SIZE)
   local clip = hs.pasteboard.getContents()
   local before = ghosttyPIDs()
   hs.task.new("/usr/bin/open", nil, {
      "-na", "Ghostty", "--args",
      "--command=/bin/zsh -l", "--window-save-state=never",
      -- Only this process gets the key, so the usual Ghostty windows never float.
      "--keybind=" .. M.FLOAT_KEYBIND .. "=toggle_window_float_on_top",
   }):start()
   local started = hs.timer.secondsSinceEpoch()
   -- A global: a local timer would be garbage-collected and the window never moved. A second press while
   -- the first window is still coming up would orphan the running one, so one poll at a time.
   if quickTermPoll then quickTermPoll:stop() end
   quickTermPoll = hs.timer.doEvery(0.05, function()
      local w = newGhosttyWindow(before)
      if not w then
         if hs.timer.secondsSinceEpoch() - started > M.WAIT_SECONDS then
            quickTermPoll:stop(); logUse("timeout")
         end
         return
      end
      quickTermPoll:stop()
      -- Read by a counter of window moves made by hand, kept outside this repo, to skip the move made here.
      quickTermMoved = { id = w:id(), at = hs.timer.secondsSinceEpoch() }
      w:setFrame(target, 0)
      w:focus()
      hs.eventtap.keyStroke(M.FLOAT_MODS, "f12", 0, w:application())
      local f = w:frame()
      local where = string.format("mouse=%.0f,%.0f\twindow=%.0f,%.0f,%.0fx%.0f", mouse.x, mouse.y, f.x, f.y, f.w, f.h)
      if not M.should_paste(clip) then logUse("empty\t" .. where); return end
      -- The shell needs a moment after the window shows before it reads input.
      hs.timer.doAfter(0.3, function()
         local line = M.paste_line(clip, hs.pasteboard.getContents())
         if not line then logUse("changed\t" .. where); return end
         -- The checked line alone: a newline copied after it would run it. The clipboard keeps the trimmed
         -- line, since putting the old text back could land before Ghostty has read it.
         if line ~= clip then hs.pasteboard.setContents(line) end
         hs.eventtap.keyStroke({ "cmd" }, "v", 0, w:application())
         logUse("pasted\t" .. where)
      end)
   end)
end

function M.setup()
   -- Safe to call twice (a local copy loaded as well): one binding, so one press opens one window.
   if quickTermKey then quickTermKey:delete() end
   quickTermKey = hs.hotkey.bind(M.MODS, M.KEY, M.open)
   if not quickTermKey then hs.alert.show("quick_term: Caps Lock+" .. M.KEY:upper() .. " is taken") end
end

return M
