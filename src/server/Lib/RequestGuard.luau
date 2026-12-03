--[[
	RequestGuard  (ServerScriptService.Server.Lib.RequestGuard)
	Stops one player from flooding another with requests (circle invites,
	trade requests). One guard per kind of request:

	  local guard = RequestGuard.new()
	  local ok, reason, seconds = guard:Check(from, to)   -- before sending
	  guard:Declined(from, to)   -- they said no, or let it expire
	  guard:Accepted(from, to)   -- they said yes: the slate is wiped

	• After a decline (or an ignored request) the same sender has to wait
	  before asking that player again: Base seconds, then twice as long for
	  every further decline, up to Max. Accepting resets it.
	• Remembered by user id, so leaving and rejoining doesn't reset it.
	• Entries are forgotten once they've been quiet for a while, so memory
	  stays small on long-running servers.
	The receiver's own "Requests" privacy choice is checked by the caller
	(SettingsService.CanView(target, "Requests", relation)).
]]

local RequestGuard = {}
RequestGuard.__index = RequestGuard

RequestGuard.Base = 20 -- seconds after the first decline
RequestGuard.Max = 600 -- longest wait (10 minutes)

-- `clock` (seconds) can be swapped in tests; defaults to os.clock.
function RequestGuard.new(clock: (() -> number)?)
	return setmetatable({ Blocks = {}, Clock = clock or os.clock }, RequestGuard)
end

local function key(from: Player, to: Player): string
	return from.UserId .. ">" .. to.UserId
end

-- ok, "TooSoon", seconds left
function RequestGuard:Check(from: Player, to: Player): (boolean, string?, number?)
	local block = self.Blocks[key(from, to)]
	if block then
		local left = block.Until - self.Clock()
		if left > 0 then
			return false, "TooSoon", math.ceil(left)
		end
	end
	return true, nil, nil
end

function RequestGuard:Declined(from: Player, to: Player)
	local k = key(from, to)
	local block = self.Blocks[k] or { Declines = 0, Until = 0 }
	block.Declines += 1
	block.Until = self.Clock() + math.min(RequestGuard.Max, RequestGuard.Base * 2 ^ (block.Declines - 1))
	self.Blocks[k] = block
end

function RequestGuard:Accepted(from: Player, to: Player)
	self.Blocks[key(from, to)] = nil
end

-- Forgets blocks that ran out long enough ago (call now and then).
function RequestGuard:Prune()
	local now = self.Clock()
	for k, block in pairs(self.Blocks) do
		if now - block.Until > RequestGuard.Max then
			self.Blocks[k] = nil
		end
	end
end

return RequestGuard
