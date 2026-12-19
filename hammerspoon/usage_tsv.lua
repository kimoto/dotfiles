-- Counts uses of named features in memory and appends them to a per-day count file in batches, the shape
-- bin/tmux_usage_flush.sh writes ("<YYYY-MM-DD>\t<name>\t<count>"), so bin/usage_tsv_report.sh reads them all.
-- Plain Lua for Hammerspoon and Neovim alike (config/nvim links here); a use costs no write and no process.
-- Next to the counts goes `names`, every name that could have been counted, so the report can list the unused.
local M = {}

-- Names only, as tmux's: never a key's text, a path or anything typed.
function M.valid(name)
   return type(name) == "string" and #name <= 40 and name:match("^[a-z][a-z0-9-]*$") ~= nil
end

-- A description such as "Window: focus right" as a name, "window-focus-right"; nil when nothing is left.
function M.slug(text)
   if type(text) ~= "string" then return nil end
   local name = text:lower():gsub("[^a-z0-9]+", "-"):gsub("^-+", "")
   if name:match("^[0-9]") then name = "n" .. name end
   name = name:sub(1, 40):gsub("-+$", "")
   return M.valid(name) and name or nil
end

-- opts.dir: where usage.tsv and names go. opts.mkdir(dir): makes it (vim.fn.mkdir, hs.fs.mkdir).
-- opts.batch: uses held before a write (default 20). opts.day(): today as YYYY-MM-DD (tests).
-- opts.id: this process's id, so two processes never write the same temporary file.
function M.new(opts)
   local self = {
      dir = opts.dir, mkdir = opts.mkdir, batch = opts.batch or 20,
      id = tostring(opts.id or tostring({}):match("0x%x+") or os.time()),
      day = opts.day or function() return os.date("%Y-%m-%d") end,
      counts = {}, pending = 0, known = {}, order = {}, today = nil,
   }

   function self.register(name)
      if M.valid(name) and not self.known[name] then
         self.known[name] = true
         self.order[#self.order + 1] = name
      end
      return M.valid(name)
   end

   -- Names already in the file stay: another process (an editor without LSP, a menu never opened) may not
   -- have registered every name this one did.
   local function writeNames()
      local all, names = {}, {}
      local old = io.open(self.dir .. "/names")
      if old then
         for line in old:lines() do if M.valid(line) then all[line] = true end end
         old:close()
      end
      for _, name in ipairs(self.order) do all[name] = true end
      for name in pairs(all) do names[#names + 1] = name end
      table.sort(names)
      -- Written aside and renamed, so another process reading it never sees half a file.
      local tmp = self.dir .. "/names." .. self.id
      local f = io.open(tmp, "w")
      if not f then return end
      local wrote = f:write(table.concat(names, "\n"), "\n")
      wrote = f:close() and wrote
      if not (wrote and os.rename(tmp, self.dir .. "/names")) then os.remove(tmp) end
   end

   function self.flush()
      if next(self.counts) == nil then return end
      if self.mkdir then pcall(self.mkdir, self.dir) end
      -- Kept when the file cannot be opened, and tried again at the next flush: after another batch, not
      -- on every use. Once a write has begun they are dropped whatever it did: written again, a part that did land
      -- would be counted twice.
      local f = io.open(self.dir .. "/usage.tsv", "a")
      if not f then
         self.pending = 0
         return
      end
      local lines = {}
      for name, n in pairs(self.counts) do lines[#lines + 1] = self.today .. "\t" .. name .. "\t" .. n end
      table.sort(lines)
      self.counts, self.pending = {}, 0
      -- A write that failed, in any process, may have left half a line: start on a fresh one.
      local tail = io.open(self.dir .. "/usage.tsv", "r")
      local fresh = ""
      if tail then
         if tail:seek("end", -1) and tail:read(1) ~= "\n" then fresh = "\n" end
         tail:close()
      end
      local wrote = f:write(fresh, table.concat(lines, "\n"), "\n")
      wrote = f:close() and wrote
      if wrote then writeNames() end
   end

   function self.hit(name)
      if not self.known[name] then return end
      local today = self.day()
      -- A batch holds one day's uses: the day goes on every line it writes. Uses of a day that could not
      -- be written are dropped, never put on the next day.
      if today ~= self.today then
         self.flush()
         self.counts, self.pending = {}, 0
      end
      self.today = today
      self.counts[name] = (self.counts[name] or 0) + 1
      self.pending = self.pending + 1
      if self.pending >= self.batch then self.flush() end
   end

   -- fn, counted under name each time it runs; fn itself when the name is not one the file may hold.
   function self.wrap(name, fn)
      if not self.register(name) or type(fn) ~= "function" then return fn end
      return function(...)
         self.hit(name)
         return fn(...)
      end
   end

   return self
end

-- fn counted under name by the counter init.lua keeps in the global featureUsage; fn as it is where there
-- is none (a test that loads one module alone).
function M.track(name, fn)
   local counter = rawget(_G, "featureUsage")
   return counter and counter.wrap(name, fn) or fn
end

return M
