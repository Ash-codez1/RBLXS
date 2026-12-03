--[[
	TravelCheck  (ServerScriptService.Server.Lib.TravelCheck)
	"Could this player really have got here that fast?"

	Rewards that depend on where you're standing (Memory Stars, talking to
	people, visiting districts, world actions) are also checked against the
	place and time of the player's last such reward. Moving further than
	Grace + MaxSpeed × seconds since then means the character was
	teleported (an exploit), so the reward waits until the trip would have
	been possible on foot. Normal play never notices: walking is 16 studs/s
	and MaxSpeed allows twice that.

	local tracker = TravelCheck.new()
	tracker:Allow(player, position) -> boolean   (records the spot when allowed)
	tracker:Reset(player)                        (respawned: starts afresh)
]]

local TravelCheck = {}
TravelCheck.__index = TravelCheck

TravelCheck.MaxSpeed = 32 -- studs per second (twice the default walk speed)
TravelCheck.Grace = 50 -- studs that never count (things right next to each other)

function TravelCheck.new(clock: (() -> number)?)
	return setmetatable({ Last = {}, Clock = clock or os.clock }, TravelCheck)
end

function TravelCheck:Allow(player: Player, position: Vector3): boolean
	local now = self.Clock()
	local last = self.Last[player]
	if last then
		local distance = (position - last.Position).Magnitude
		if distance > TravelCheck.Grace + TravelCheck.MaxSpeed * (now - last.Time) then
			return false
		end
	end
	self.Last[player] = { Position = position, Time = now }
	return true
end

function TravelCheck:Reset(player: Player)
	self.Last[player] = nil
end

return TravelCheck
