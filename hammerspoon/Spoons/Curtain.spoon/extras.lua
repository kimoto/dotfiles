-- Rules for the curtain's opt-in additions, each off until a setting in init.lua turns it on, so a
-- machine that only loads the Spoon keeps the plain curtain. Mac only: the Windows port follows logic.lua,
-- not this file. Plain Lua, tested by test/curtain_extras_test.lua.
local M = {}

local function auto(from) return from ~= nil and from ~= "" end

-- Use with no end declared (openAfter): after that much use with no end declared, an end OPEN_WARN
-- ahead is set as "open", so the curtain asks how long this goes on. Declared: an end the owner chose
-- (however far), or an automatic one within OPEN_NEAR. A nightly end hours away is no answer to
-- "how long". Away (idle OPEN_IDLE) or the curtain up starts the count again.
M.OPEN_WARN = 5 * 60
M.OPEN_NEAR = 60 * 60
M.OPEN_IDLE = 5 * 60
function M.declared(deadline, from, now)
   return deadline ~= nil and (not auto(from) or deadline - now <= M.OPEN_NEAR)
end
-- since: when the undeclared use began (nil: not counting); after: openAfter. Returns the new since and,
-- when the curtain should be set now, the end to set.
function M.open_step(since, deadline, from, now, idle, busy, after)
   if busy or (idle or 0) >= M.OPEN_IDLE or M.declared(deadline, from, now) then return nil end
   if not since then return now - (idle or 0) end
   if now - since >= after then return nil, now + M.OPEN_WARN end
   return since
end
-- The count kept across a reload: stateDir/open-since holds "since seen", seen moving once a minute.
-- Taken back only when seen is within OPEN_IDLE, so a Mac off or asleep since does not count.
function M.open_resume(text, now)
   local since, seen = tostring(text or ""):match("^(%d+) (%d+)")
   since, seen = tonumber(since), tonumber(seen)
   if not since or since > now or seen > now or now - seen >= M.OPEN_IDLE then return nil end
   return since
end
-- The open end is a question ("how long?"), not a promise the owner made, so its curtain takes a
-- number key however often it came back; other ends keep logic.needs_hold.
function M.open_needs_hold(from, needs)
   if from == "open" then return false end
   return needs
end

-- Time left at shares of the whole end (shareMarks), on top of logic.HINT_MARKS: a long end gives no
-- sign until its last two minutes otherwise. span: seconds from setting the end to the end. A share
-- under SHARE_MIN is left to the fixed marks, which already cover it.
M.SHARE_MIN = 150
function M.share_due(left, span, shown, late, shares)
   if not span or span <= 0 then return nil end
   for _, share in ipairs(shares or {}) do
      local mark = math.floor(span * share)
      if mark >= M.SHARE_MIN and left <= mark and left > mark - late and not shown[mark] then return mark end
   end
   return nil
end

return M
