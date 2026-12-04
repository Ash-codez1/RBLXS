--[[
	Lifetime  (ServerScriptService.Server.Lib.Lifetime)
	Records that outlive any one life, used by achievements, profiles and
	the "Richest life" leaderboard: the highest net worth reached, careers,
	homes and cars ever held, and the highest career level.

	Record(d, life) runs inside a DataService.Update after anything changes
	a life: decisions, world actions, people and money actions, group
	decisions and city events. (Before Phase 11 only decisions recorded, so
	a fortune or a mansion from a city event could be missed.)
]]

local Consequences = require(script.Parent.Consequences)

local Lifetime = {}

function Lifetime.Record(d, life)
	local lifetime = d.Lifetime
	lifetime.HighestNetWorth = math.max(lifetime.HighestNetWorth or 0, Consequences.NetWorth(life))
	if life.Career and life.Career.Id ~= "None" then
		lifetime.CareersHeld[life.Career.Id] = true
	end
	lifetime.TopCareerLevel = math.max(lifetime.TopCareerLevel or 0, life.PeakCareerLevel or 0, life.Career and life.Career.Level or 0)
	for assetId in pairs(life.Assets or {}) do
		lifetime.AssetsOwned[assetId] = true
	end
end

return Lifetime
