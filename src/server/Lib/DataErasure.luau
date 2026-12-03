--[[
	DataErasure  (ServerScriptService.Server.Lib.DataErasure)
	Deletes what this game stores about one player. Use it when Roblox sends
	you a "Right to be forgotten" request (it gives you the user id).

	From the Studio command bar, with the published place open and
	Game Settings → Security → Enable Studio Access to API Services on:

	  require(game.ServerScriptService.Server.Lib.DataErasure).Erase(123456789)

	What it removes, and prints:
	  1. the player's save (every life, Coins, items, settings, achievements,
	     history, trades);
	  2. their entry on every global leaderboard.
	The trade ledger holds no player ids (Lib/TradeLedger), so there's
	nothing of theirs in it to remove.
	If they happen to be playing, their server can't write the save back: it
	no longer holds the lock, so it asks them to rejoin instead.
	Not covered: other players' own trade logs keep the display name of the
	person they traded with (their last 20 trades), as those belong to the
	other players' saves.
]]

local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local Leaderboards = require(Shared.Data.Leaderboards)

local DataErasure = {}

--[[
	Returns { Removed = { "store/key", … }, Errors = { "store/key: error", … } }.
	`service` replaces DataStoreService (tests).
]]
function DataErasure.Erase(userId: number, service: any?)
	assert(type(userId) == "number" and userId > 0 and userId % 1 == 0, "DataErasure.Erase(userId): userId must be a Roblox user id")
	local stores = service or DataStoreService
	local report = { Removed = {}, Errors = {} }
	local function remove(label: string, fn: () -> ())
		local ok, err = pcall(fn)
		if ok then
			table.insert(report.Removed, label)
		else
			table.insert(report.Errors, label .. ": " .. tostring(err))
		end
	end

	-- 1. The save itself.
	local key = Config.DataKeyPrefix .. userId
	remove(Config.DataStoreName .. "/" .. key, function()
		stores:GetDataStore(Config.DataStoreName):RemoveAsync(key)
	end)

	-- 2. Leaderboards.
	for _, board in ipairs(Leaderboards.List) do
		local name = Leaderboards.StorePrefix .. board.Id
		remove(name .. "/" .. userId, function()
			stores:GetOrderedDataStore(name):RemoveAsync(tostring(userId))
		end)
	end

	print(("[DataErasure] User %d: removed %d entries, %d errors."):format(userId, #report.Removed, #report.Errors))
	for _, problem in ipairs(report.Errors) do
		warn("[DataErasure] " .. problem)
	end
	return report
end

return DataErasure
