-- The placement and paste rules in hammerspoon/quick_term.lua in plain Lua, no Hammerspoon.
-- Run from the repo root: luajit test/quick_term_test.lua (test/quick_term.bats does).
local T = dofile("hammerspoon/quick_term.lua")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end

local screen = { x = 0, y = 25, w = 1440, h = 875 }
local size = { w = 760, h = 300 }
local f = T.frame_near({ x = 700, y = 300 }, screen, size)
eq("centred under the pointer x", f.x, 320)
eq("below the pointer y", f.y, 300 + T.GAP)
f = T.frame_near({ x = 700, y = 850 }, screen, size)
eq("no room below: above", f.y, 850 - T.GAP - 300)
f = T.frame_near({ x = 700, y = 900 - T.GAP - 300 }, screen, size)
eq("exactly fits below: below", f.y, 900 - 300)
f = T.frame_near({ x = 10, y = 300 }, screen, size)
eq("left edge: kept on screen", f.x, 0)
f = T.frame_near({ x = 1430, y = 300 }, screen, size)
eq("right edge: kept on screen", f.x, 1440 - 760)
f = T.frame_near({ x = 700, y = 30 }, { x = 0, y = 25, w = 1440, h = 200 }, size)
eq("screen shorter than the window: top", f.y, 25)
local second = { x = 1440, y = -200, w = 1920, h = 1080 }
f = T.frame_near({ x = 2400, y = 100 }, second, size)
eq("second screen x", f.x, 2400 - 380)
eq("second screen y", f.y, 100 + T.GAP)

eq("paste a command", T.should_paste("sh ~/x.sh"), true)
eq("paste: spaces and a newline around it", T.should_paste("  sh ~/x.sh\n"), true)
eq("paste: exactly the limit", T.should_paste(string.rep("a", T.MAX_PASTE)), true)
eq("trimmed: the newline copied after a command goes", T.trimmed("  rm -rf build\n"), "rm -rf build")
eq("no paste: empty", T.should_paste(""), false)
eq("no paste: blank", T.should_paste("  \n"), false)
eq("no paste: not text", T.should_paste(nil), false)
eq("no paste: two lines", T.should_paste("cd ~\nls"), false)
eq("no paste: a carriage return inside", T.should_paste("cd ~\rls"), false)
eq("paste: Japanese and a dash", T.should_paste("echo 日本語 — ok"), true)
eq("no paste: an escape inside", T.should_paste("ls\27[201~"), false)
eq("no paste: a tab inside", T.should_paste("ls\t-l"), false)
eq("no paste: a huge clipboard", T.should_paste(string.rep(" ", T.MAX_PASTE * 8) .. "ls"), false)
eq("paste line: the checked line, trimmed", T.paste_line(" ls -l\n", " ls -l\n"), "ls -l")
eq("paste line: none once the clipboard changed", T.paste_line("ls", "rm -rf build\n"), nil)
eq("paste line: none for what was never one command", T.paste_line("a\nb", "a\nb"), nil)
eq("no paste: too long", T.should_paste(string.rep("a", T.MAX_PASTE + 1)), false)

if fails > 0 then os.exit(1) end
print("ok")
