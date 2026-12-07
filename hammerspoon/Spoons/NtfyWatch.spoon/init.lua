--- === NtfyWatch ===
---
--- Shows the messages of a self-hosted ntfy server on this Mac, with a sound: a notification, and for
--- the highest priority a large message across the screen. It keeps one `curl` stream open to the
--- server and reconnects on its own. Rules (what is shown, how long to wait before reconnecting): logic.lua.
---
--- The access token is read from the Keychain and handed to curl on its standard input, so it is
--- never in a command line or a file. Store it once (it asks for the token, nothing goes in history):
---   security add-generic-password -a "$USER" -s ntfywatch -w
---
--- Opt in per machine, in ~/.hammerspoon.local (the server's name stays out of this repo):
---   local ntfy = hs.loadSpoon("NtfyWatch")
---   ntfy.server = "https://ntfy.example.com"
---   ntfy.topics = { "alerts", "status" }
---   ntfy:start()

local obj = {}
obj.__index = obj
obj.name = "NtfyWatch"
obj.version = "1.0"
obj.license = "MIT - https://opensource.org/licenses/MIT"

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$")
local L = dofile(HERE .. "/logic.lua")
obj.logic = L

-- Settings. Each one can be changed before start().
obj.server = nil
obj.topics = {}
-- The Keychain item holding the read-only token.
obj.keychainService = "ntfywatch"
-- Priority 4 and up: what needs the owner's hands. Lower ones are in the app, not on this screen.
obj.minPriority = 4
-- A macOS system sound; Funk is loud and short.
obj.sound = "Funk"

local ALERT_SECONDS = 20

local function token(service)
   local out, ok = hs.execute("/usr/bin/security find-generic-password -a \"$USER\" -s '" .. service .. "' -w 2>/dev/null")
   if not ok then return nil end
   out = out:gsub("%s+$", "")
   return out ~= "" and out or nil
end

function obj:show(msg)
   local level = L.level(msg.priority)
   local snd = hs.sound.getByName(self.sound)
   if snd then snd:play() end
   hs.notify.new({ title = msg.title, informativeText = msg.message, withdrawAfter = 0 }):send()
   if level == "urgent" then
      hs.alert.show(msg.title .. "\n" .. msg.message, { textSize = 48, radius = 12, atScreenEdge = 0 },
         hs.screen.mainScreen(), ALERT_SECONDS)
   end
end

function obj:connect()
   if self.stopped then return end
   local tk = token(self.keychainService)
   if not tk then
      hs.printf("NtfyWatch: no token in the Keychain item '%s'", self.keychainService)
      return
   end
   local url = self.server .. "/" .. table.concat(self.topics, ",") .. "/json"
   local buffer = ""
   -- -K - reads the config (url and Authorization header) from stdin; -N: no buffering of the stream.
   self.task = hs.task.new("/usr/bin/curl", function()
      self.task = nil
      if self.stopped then return end
      self.failures = self.failures + 1
      hs.timer.doAfter(L.backoff(self.failures), function() self:connect() end)
   end, function(_, out)
      local lines
      lines, buffer = L.lines(buffer, out or "")
      self.failures = 0
      for _, line in ipairs(lines) do
         local msg = L.parse(line, hs.json.decode)
         if msg and L.accept(msg, self.seen, self.minPriority) then self:show(msg) end
      end
      return true
   end, { "-sN", "-K", "-" })
   self.task:setInput(L.curl_config(url, tk))
   self.task:start()
end

function obj:start()
   if not self.server or #self.topics == 0 then
      hs.printf("NtfyWatch: set server and topics before start()")
      return self
   end
   self.stopped = false
   self.failures = 0
   self.seen = { ids = {}, order = {} }
   self:connect()
   return self
end

function obj:stop()
   self.stopped = true
   if self.task then self.task:terminate() end
   return self
end

return obj
