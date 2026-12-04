--[[
	CollectiblesController  (StarterPlayerScripts.Client.Controllers.CollectiblesController)
	✨ Memory Stars in Lifeville: stars you've already found are hidden on
	your screen (their prompt and sparkle switch off), and collecting one
	asks the server (CollectibleService), which checks you're next to it.
	On Low graphics no star sparkles (the glowing star is still easy to see).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Collectibles = require(Shared.Data.Collectibles)

local DataController = require(script.Parent.DataController)
local AudioController = require(script.Parent.AudioController)
local GraphicsController = require(script.Parent.GraphicsController)

local CollectiblesController = {}
CollectiblesController.Priority = 69

local busy = false

local function apply(star: BasePart)
	local data = DataController.Get()
	local found = data ~= nil and data.Collectibles[star:GetAttribute("CYL_Star")] == true
	star.Transparency = if found then 1 else 0
	local prompt = star:FindFirstChildOfClass("ProximityPrompt")
	if prompt then
		prompt.Enabled = not found
	end
	local sparkle = star:FindFirstChildOfClass("ParticleEmitter")
	if sparkle then
		sparkle.Enabled = not found and not GraphicsController.IsLow()
	end
end

function CollectiblesController.Refresh()
	for _, star in ipairs(CollectionService:GetTagged("CYL_Star")) do
		apply(star)
	end
end

function CollectiblesController.Collect(starId: string)
	if busy then
		return false
	end
	busy = true
	local ok, result = Net.Invoke("CollectStar", starId)
	busy = false
	local Explore = require(script.Parent.ExploreController)
	if ok then
		AudioController.Play("Positive")
		Explore.ShowCard("✨ Memory Star found!", ("%d of %d found · +%d 🪙"):format(result.Found, result.Total, result.Coins) .. (if result.Found == result.Total then "\n🌟 You found them all!" else ""), nil, "Result")
	elseif result ~= "AlreadyFound" then
		local why = if result == "TooFar" then "Get a little closer." elseif result == "Locked" then "This part of town hasn't opened for your life yet." elseif result == "TooFast" then "Catch your breath for a moment, then try again." else "Couldn't collect it right now."
		Explore.ShowCard("✨ Memory Star", why, nil, "Problem")
	end
	CollectiblesController.Refresh()
	return ok, result
end

function CollectiblesController.Found(): number
	local data = DataController.Get()
	local n = 0
	for id in pairs(data and data.Collectibles or {}) do
		if Collectibles.ById[id] then
			n += 1
		end
	end
	return n
end

function CollectiblesController.Init() end

function CollectiblesController.Start()
	CollectionService:GetInstanceAddedSignal("CYL_Star"):Connect(apply)
	DataController.Changed:Connect(function(_, changed)
		if DataController.Touches(changed, "Collectibles") then
			CollectiblesController.Refresh()
		end
	end)
	GraphicsController.Changed:Connect(CollectiblesController.Refresh)
	CollectiblesController.Refresh()
end

return CollectiblesController
