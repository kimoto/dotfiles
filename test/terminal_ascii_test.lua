-- hammerspoon/terminal_ascii.lua against a stand-in for Hammerspoon, in plain Lua.
-- Run from the repo root: luajit test/terminal_ascii_test.lua (test/terminal_ascii.bats does).
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

local JAPANESE, ENGLISH = "dev.ensan.inputmethod.azooKeyMac.Japanese", "com.apple.keylayout.ABC"
local source, sets, onEvent, started = JAPANESE, 0, nil, false
local watcher = { activated = "activated", deactivated = "deactivated", terminated = "terminated" }
function watcher.new(fn)
   onEvent = fn
   return { start = function() started = true end }
end
hs = {
   application = { watcher = watcher },
   keycodes = { currentSourceID = function(id)
      if id then source, sets = id, sets + 1 end
      return source
   end },
}
package.loaded.usage_tsv = { track = function(_, fn) return fn end }

dofile("hammerspoon/terminal_ascii.lua").setup()
eq("the watcher runs", started, true)
eq("and is kept in a global", terminalAsciiWatcher ~= nil, true)

local function app(id) return { bundleID = function() return id end } end
local GHOSTTY = app("com.mitchellh.ghostty")

local CHROME = app("com.google.Chrome")

onEvent("Google Chrome", "activated", CHROME)
eq("another app keeps Japanese", source, JAPANESE)
onEvent("Ghostty", "activated", nil)
eq("an app that is already gone changes nothing", source, JAPANESE)
onEvent("Ghostty", "activated", GHOSTTY)
eq("the terminal comes forward in English", source, ENGLISH)
onEvent("Google Chrome", "deactivated", CHROME)
eq("another app leaving changes nothing", source, ENGLISH)
onEvent("Ghostty", "deactivated", GHOSTTY)
eq("leaving puts Japanese back", source, JAPANESE)

onEvent("Ghostty", "activated", GHOSTTY)
onEvent("Ghostty", "terminated", GHOSTTY)
eq("quitting puts Japanese back too", source, JAPANESE)

onEvent("Ghostty", "activated", GHOSTTY)
source = "com.google.inputmethod.Japanese.base"
onEvent("Ghostty", "deactivated", GHOSTTY)
eq("a source picked by hand stays", source, "com.google.inputmethod.Japanese.base")

source, sets = ENGLISH, 0
onEvent("Ghostty", "activated", GHOSTTY)
onEvent("Ghostty", "deactivated", GHOSTTY)
eq("English before stays English", source, ENGLISH)
eq("and is never set again", sets, 0)

source = "com.google.inputmethod.Japanese.Roman"
onEvent("Ghostty", "activated", GHOSTTY)
eq("an input method's English mode is English", source, "com.google.inputmethod.Japanese.Roman")
source = "com.google.inputmethod.Japanese.FullWidthRoman"
onEvent("Ghostty", "activated", GHOSTTY)
eq("full-width letters are not", source, ENGLISH)

if fails > 0 then os.exit(1) end
print("ok")
