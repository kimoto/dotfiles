#!/usr/bin/env bats

# The Guide spoon's rules run in plain LuaJIT and its MCP server in plain python3, so CI checks both
# without a Mac or Hammerspoon. The drawing itself is only checked on a Mac.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
}

@test "guide logic: every rule holds" {
    run luajit test/guide_logic_test.lua
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "guide mcp: speaks MCP over stdio and reaches the spoon with its token" {
    run python3 -B -m unittest test/guide_mcp_test.py
    [ "$status" -eq 0 ]
}

@test "guide finds an app menu item even when the focused window has children" {
    luajit - <<'LUA'
local function element(attrs)
   attrs.attributeValue = function(self, key) return self[key] end
   attrs.setTimeout = function() end
   return attrs
end
local win = element({ AXChildren = { element({ AXTitle = "Document" }) } })
local item = element({ AXTitle = "Export", AXFrame = { x = 10, y = 20, w = 60, h = 30 } })
local root = element({ AXFocusedWindow = win, AXChildren = { element({ AXChildren = { item } }) } })
hs = {
   canvas = { windowLevels = { floating = 1 } },
   application = { get = function() return { name = function() return "Editor" end } end },
   axuielement = { applicationElement = function() return root end },
   timer = { secondsSinceEpoch = function() return 0 end },
}
local guide = dofile("hammerspoon/Spoons/Guide.spoon/init.lua")
local frame = assert(guide:resolve({ app = "Editor", text = "Export" }))
assert(frame.x == 10 and frame.y == 20)
LUA
}
