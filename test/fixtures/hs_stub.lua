-- A stand-in for Hammerspoon's `hs`, enough to load hammerspoon/translate.lua
-- under plain luajit and drive its keys: hotkeys, the copy, the menu, the
-- task it starts and the popups it opens (their page, every update() sent to
-- it, and its message handler) are recorded in `stub`, and timers run when the
-- test says. Everything else answers with an object that accepts any call.

-- Hammerspoon puts its config dir on the module path; so does the stub.
package.path = debug.getinfo(1, "S").source:match("^@(.*)/test/fixtures/") .. "/hammerspoon/?.lua;" .. package.path

stub = { hotkeys = {}, tasks = {}, keystrokes = {}, choosers = {}, timers = {}, taps = {}, changeCount = 0,
         mouse = { x = 100, y = 100 }, leftDown = true, screen = { x = 0, y = 0, w = 1440, h = 900 },
         popups = {}, pasted = {}, written = {}, clipboard = "the copied text",
         -- Where the selection is: the app in front, and the role of its focused element.
         app = "com.apple.TextEdit", role = "AXStaticText" }

local any
any = setmetatable({}, {
   __index = function() return any end,
   __call = function() return any end,
})

local function chain(t)
   return setmetatable(t, { __index = function() return function(self) return self end end })
end

-- stub.screen is the display under the mouse; a test can move its origin.
local screen = { frame = function() return stub.screen end }

-- Enough JSON for update()'s arguments and the settings form: strings,
-- booleans, arrays of them, and objects of strings (keys sorted).
local function json(v)
   if type(v) == "table" and #v == 0 and next(v) then
      local keys = {}
      for k in pairs(v) do table.insert(keys, k) end
      table.sort(keys)
      for i, k in ipairs(keys) do keys[i] = json(k) .. ":" .. json(v[k]) end
      return "{" .. table.concat(keys, ",") .. "}"
   elseif type(v) == "table" then
      local parts = {}
      for i = 1, #v do parts[i] = json(v[i]) end
      return "[" .. table.concat(parts, ",") .. "]"
   elseif type(v) == "string" then
      return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
   end
   return tostring(v)
end

-- The handler a popup's page posts to; the next webview created takes it.
local pendingHandler

hs = setmetatable({
   configdir = "/hs",
   mouse = {
      absolutePosition = function() return { x = stub.mouse.x, y = stub.mouse.y } end,
      getCurrentScreen = function() return screen end,
   },
   screen = { mainScreen = function() return screen end, find = function() return screen end },
   hotkey = {
      bind = function(mods, key, pressed, released)
         stub.hotkeys[table.concat(mods, "+") .. "+" .. key] = released or pressed
      end,
   },
   eventtap = {
      keyStroke = function(mods, key)
         table.insert(stub.keystrokes, table.concat(mods, "+") .. "+" .. key)
         stub.changeCount = stub.changeCount + 1  -- the app copies the selection
      end,
      checkMouseButtons = function() return { left = stub.leftDown } end,
      -- Kept, so a test can send an event through the watcher it made.
      new = function(types, fn)
         local tap = chain({ types = types, fn = fn, stopped = false })
         function tap:stop() self.stopped = true; return self end
         table.insert(stub.taps, tap)
         return tap
      end,
      event = { types = { keyDown = 10, leftMouseDragged = 6, leftMouseUp = 2 } },
   },
   keycodes = { map = { escape = 53 } },
   json = { encode = json },
   -- NSTemporaryDirectory(): the user's own, ending in a slash.
   fs = { temporaryDirectory = function() return (os.getenv("BATS_TEST_TMPDIR") or "/tmp") .. "/" end },
   base64 = { decode = function(s) return "PNG:" .. s end },
   image = {
      imageFromPath = function(path)
         local f = io.open(path, "rb")
         local data = f and f:read("*a")
         if f then f:close() end
         table.insert(stub.written, path)
         return data and { data = data } or nil
      end,
   },
   webview = {
      usercontent = {
         new = function()
            return { setCallback = function(self, fn) pendingHandler = fn; return self end }
         end,
      },
      new = function(rect)
         local view = chain({ updates = {}, handler = pendingHandler, rect = rect })
         -- A copy, as Hammerspoon's is: a frame read earlier does not move with the window.
         function view:frame(f)
            if f then self.rect = f; return self end
            return { x = self.rect.x, y = self.rect.y, w = self.rect.w, h = self.rect.h }
         end
         function view:html(page) self.page = page; return self end
         function view:evaluateJavaScript(js) table.insert(self.updates, js); return self end
         function view:delete() self.deleted = true end
         function view:allowTextEntry(on) self.textEntry = on; return self end
         function view:topLeft(p) self.rect.x, self.rect.y = p.x, p.y; return self end
         -- Posts a message from this popup's page, as the page's JavaScript would.
         function view:post(body) self.handler({ body = body }) end
         table.insert(stub.popups, view)
         return view
      end,
   },
   application = {
      frontmostApplication = function() return { bundleID = function() return stub.app end } end,
   },
   axuielement = {
      systemWideElement = function()
         return { attributeValue = function()
            if not stub.role then return nil end
            return { attributeValue = function() return stub.role end }
         end }
      end,
   },
   pasteboard = {
      changeCount = function() return stub.changeCount end,
      getContents = function() return stub.clipboard end,
      setContents = function(text) table.insert(stub.pasted, text) end,
      writeAllData = function(data) table.insert(stub.pasted, data); return true end,
      writeObjects = function(image) table.insert(stub.pasted, image.data); return true end,
   },
   timer = {
      secondsSinceEpoch = function() return 0 end,
      doEvery = function(_, fn)
         local t = chain({ stopped = false, stop = function(self) self.stopped = true end })
         t.fn = fn
         table.insert(stub.timers, t)
         return t
      end,
      doAfter = function(_, fn) fn() end,
   },
   chooser = {
      new = function(callback)
         local c = chain({ callback = callback })
         function c:choices(list) self.list = list; return self end
         table.insert(stub.choosers, c)
         return c
      end,
   },
   task = {
      new = function(path, done, stream, argv)
         if type(stream) == "table" then stream, argv = nil, stream end  -- the stream callback is optional
         local t = chain({ path = path, argv = argv, done = done, stream = stream, input = false,
                          terminated = false })
         function t:isRunning() return false end
         function t:setInput(data) self.input = (self.input or "") .. data; return self end
         function t:closeInput() self.closed = true; return self end
         function t:terminate() self.terminated = true; return self end
         table.insert(stub.tasks, t)
         return t
      end,
   },
}, { __index = function() return any end })

-- Runs every live timer once, as the clock ticking past its interval would.
function stub.tick()
   for _, t in ipairs(stub.timers) do
      if not t.stopped then t.fn() end
   end
end

-- The job run() left for a task started with --wait JOB, its arguments
-- joined by spaces; nil while none was left.
function stub.sent(t)
   local f = t.argv[3] and io.open(t.argv[3])
   if not f then return nil end
   local args = {}
   for a in f:read("*a"):gmatch('"(.-)"') do table.insert(args, a) end
   f:close()
   return table.concat(args, " ")
end

-- Clicks the tab titled `label` in the newest popup, as its page would; the
-- tab of the job already shown does nothing.
function stub.tab(label)
   local view = stub.popups[#stub.popups]
   if view.page:match('class="title">([^<]*)<') == label then return end
   for job, title in view.page:match("const tabs = (%S+);"):gmatch('%["(%w+)","([^"]+)"%]') do
      if title == label then return view:post({ job = job }) end
   end
   error("no tab " .. label)
end

-- The last update() the newest popup was sent, as the JSON of its arguments.
function stub.lastUpdate()
   local view = stub.popups[#stub.popups]
   return view.updates[#view.updates]
end
