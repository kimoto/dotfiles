-- The counter in hammerspoon/usage_tsv.lua in plain Lua, no Hammerspoon or Neovim.
-- Run from the repo root: luajit test/usage_tsv_test.lua DIR (test/usage_tsv.bats does).
local U = dofile("hammerspoon/usage_tsv.lua")
local dir = assert(arg[1], "usage: usage_tsv_test.lua DIR")
local fails = 0
local function eq(name, got, want)
   if got ~= want then
      fails = fails + 1
      print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
   end
end
local function read(path)
   local f = io.open(path)
   if not f then return nil end
   local s = f:read("*a"); f:close(); return s
end

eq("slug: a description", U.slug("Window: focus right"), "window-focus-right")
eq("slug: digits first", U.slug("1st buffer"), "n1st-buffer")
eq("slug: nothing left", U.slug("!!"), nil)
eq("slug: not text", U.slug(nil), nil)
eq("slug: capped at 40", #U.slug(string.rep("ab ", 30)), 40)
eq("slug: digits first, capped too", #U.slug("1 " .. string.rep("ab ", 30)), 40)
eq("valid: a plain name", U.valid("word-back"), true)
eq("valid: a path", U.valid("/etc/passwd"), false)
eq("valid: text with spaces", U.valid("rm -rf"), false)
eq("valid: upper case", U.valid("Undo"), false)

local today = "2026-12-19"
local c = U.new({ dir = dir, batch = 3, day = function() return today end })
local undo = c.wrap("undo", function(x) return x * 2 end)
eq("wrap: returns what the function does", undo(21), 42)
eq("wrap: a bad name is not counted", c.wrap("Bad Name", print), print)
c.register("never-pressed")
c.hit("not-registered")
eq("below the batch nothing is written", read(dir .. "/usage.tsv"), nil)
undo(1); undo(1)
eq("the batch is written", read(dir .. "/usage.tsv"), "2026-12-19\tundo\t3\n")
eq("names lists every counted name", read(dir .. "/names"), "never-pressed\nundo\n")
undo(1)
today = "2026-12-20"
undo(1)
eq("a new day writes the old day's uses first", read(dir .. "/usage.tsv"),
   "2026-12-19\tundo\t3\n2026-12-19\tundo\t1\n")
c.flush()
eq("flush writes what is left", read(dir .. "/usage.tsv"),
   "2026-12-19\tundo\t3\n2026-12-19\tundo\t1\n2026-12-20\tundo\t1\n")
c.flush()
eq("an empty flush writes nothing", select(2, read(dir .. "/usage.tsv"):gsub("\n", "")), 3)

local other = U.new({ dir = dir, batch = 1, day = function() return today end })
other.wrap("only-here", function() end)()
eq("names keeps what another process registered", read(dir .. "/names"), "never-pressed\nonly-here\nundo\n")

local lost = U.new({ dir = dir .. "/missing", batch = 1, day = function() return today end })
local press = lost.wrap("press", function() end)
press()
eq("uses that cannot be written are kept", lost.counts.press, 1)
eq("and are not tried again on the next use", lost.pending, 0)
today = "2026-12-21"
press()
eq("a new day drops the day that could not be written", lost.today .. " " .. lost.counts.press, "2026-12-21 1")

local torn = io.open(dir .. "/usage.tsv", "a"); torn:write("2026-12-21\tun"); torn:close()
local after = U.new({ dir = dir, batch = 1, day = function() return "2026-12-21" end })
after.wrap("undo", function() end)()
eq("a line a failed write cut short does not swallow the next", read(dir .. "/usage.tsv"):sub(-32),
   "2026-12-21\tun\n2026-12-21\tundo\t1\n")

if fails > 0 then os.exit(1) end
print("ok")
