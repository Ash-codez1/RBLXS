--[[
	How much data the server sends a player's client.
	  lune run tests/tools/netsize.luau [pastLives]

	Builds a long-time player's save (past lives in Life History, three save
	slots in use), then plays a new life and records every DataSnapshot the
	server sends: how many there are per decision and per action, and how big
	they are (as JSON, which is close to what Roblox sends). Also prints what
	takes up the room in a save.
]]

local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")
local H = require("../harness")

local PAST_LIVES = tonumber(process.args[1]) or 30

local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")
local store = MockDataStore.new()
local h = H.new({ Quiet = true, JobId = "netsize", DataStoreService = {
	GetDataStore = function()
		return store
	end,
	GetRequestBudgetForRequestType = function()
		return 100
	end,
} })
h.run("ServerScriptService.Server.Main")
local player = h.addPlayer(1, "Veteran")
task.wait(0.05)
local LS = h.require("ServerScriptService.Server.Services.LifeService")
local DS = h.require("ServerScriptService.Server.Services.DataService")
local DT = h.require("ReplicatedStorage.Shared.Data.DataTemplate")
local rng = H.Random.new(77)

local function size(value): number
	return #serde.encode("json", value)
end

local function kb(bytes: number): string
	return ("%.1f KB"):format(bytes / 1024)
end

-- One random decision, with the odd People action first (like a player).
local function step(slot: string): any
	local life = DS.Get(player).Slots[slot]
	if rng:NextNumber() < 0.5 and #life.People > 0 then
		local person = life.People[rng:NextInteger(1, #life.People)]
		LS.Interact(player, person.Id, ({ "Time", "Gift", "Talk" })[rng:NextInteger(1, 3)])
	end
	local okS, sc = LS.GetScenario(player)
	if not okS then
		return nil
	end
	local open = {}
	for _, c in ipairs(sc.Choices) do
		if not c.Locked then
			table.insert(open, c)
		end
	end
	local _, out = LS.MakeChoice(player, sc.Id, open[rng:NextInteger(1, #open)].Id)
	return out
end

local function playLife(slot: string, name: string, maxDecisions: number?)
	DS.Update(player, function(d)
		d.Slots[slot] = DT.NewLife(name, rng:NextInteger(1, 2 ^ 30))
		d.ActiveSlot = slot
	end)
	for _ = 1, maxDecisions or 60 do
		local out = step(slot)
		if not out or out.LifeCompleted then
			break
		end
	end
end

-- 1. A long-time player: past lives, then two lives in progress.
local started = os.clock()
for i = 1, PAST_LIVES do
	playLife("Slot1", "Past" .. i)
	if i % 5 == 0 then
		print(("  %d past lives played (%.1f s)"):format(i, os.clock() - started))
	end
end
playLife("Slot2", "Second", 20)
playLife("Slot3", "Third", 12)
print(("Built a save with %d past lives in %.1f s"):format(PAST_LIVES, os.clock() - started))

-- 2. What takes up the room.
local data = DS.Get(player)
print(("\nWhole save: %s · the full copy a client gets when it joins: %s"):format(kb(size(data)), kb(size(DS.Snapshot(player)))))
local parts = {}
for key, value in pairs(data) do
	table.insert(parts, { key, size(value) })
end
table.sort(parts, function(a, b)
	return a[2] > b[2]
end)
for i = 1, math.min(8, #parts) do
	print(("  %-22s %s"):format(parts[i][1], kb(parts[i][2])))
end

-- 3. Play a new life and watch the DataSnapshot pushes.
local remotes = { h.remote("DataSnapshot") }
local ReplicatedStorage = h.game:GetService("ReplicatedStorage")
if ReplicatedStorage.Remotes:FindFirstChild("DataPatch") then
	table.insert(remotes, h.remote("DataPatch"))
end
-- A real client asks for its first full copy (GetData) as soon as its
-- scripts start; only then does the server send it changes. (Without this,
-- the server's own fallback copy, Config.FirstCopyFallback seconds after the
-- save loaded, would land in the middle of the measurements.)
local getData = ReplicatedStorage.Remotes:FindFirstChild("GetData")
if getData and ReplicatedStorage.Remotes:FindFirstChild("DataPatch") then
	local okFirst = getData.OnServerInvoke(player)
	assert(okFirst, "GetData failed")
end
task.wait(0.3)
local function drain(): (number, number)
	task.wait(0.3) -- pushes are throttled (Config.ReplicationThrottle)
	local count, bytes = 0, 0
	for _, remote in ipairs(remotes) do
		for _, fired in ipairs(remote.Fired) do
			if fired.Player == player then
				count += 1
				bytes += size(fired.Args[1])
			end
		end
		table.clear(remote.Fired)
	end
	return count, bytes
end
drain()

DS.Update(player, function(d)
	d.Slots.Slot1 = DT.NewLife("Measured", rng:NextInteger(1, 2 ^ 30))
	d.ActiveSlot = "Slot1"
end)
drain()
local decisions, actions = { n = 0, pushes = 0, bytes = 0 }, { n = 0, pushes = 0, bytes = 0 }
for _ = 1, 25 do
	local life = DS.Get(player).Slots.Slot1
	if #life.People > 0 then
		LS.Interact(player, life.People[1].Id, "Talk")
		local c, b = drain()
		actions.n += 1
		actions.pushes += c
		actions.bytes += b
	end
	local okS, sc = LS.GetScenario(player)
	if not okS then
		break
	end
	drain()
	local open = {}
	for _, c in ipairs(sc.Choices) do
		if not c.Locked then
			table.insert(open, c)
		end
	end
	local _, out = LS.MakeChoice(player, sc.Id, open[rng:NextInteger(1, #open)].Id)
	local c, b = drain()
	decisions.n += 1
	decisions.pushes += c
	decisions.bytes += b
	if out.LifeCompleted then
		break
	end
end

print("\nPushes to the client while playing:")
for _, row in ipairs({ { "per decision", decisions }, { "per People action", actions } }) do
	local r = row[2]
	print(("  %-18s %.1f pushes, %s each on average (%d measured)"):format(row[1], r.pushes / math.max(1, r.n), kb(r.bytes / math.max(1, r.pushes)), r.n))
end
local life = DS.Get(player).Slots.Slot1
local fields = {}
for key, value in pairs(life) do
	table.insert(fields, { key, size(value) })
end
table.sort(fields, function(a, b)
	return a[2] > b[2]
end)
print(("\nThe life being played (age %d): %s"):format(life.Age, kb(size(life))))
for i = 1, math.min(8, #fields) do
	print(("  %-22s %s"):format(fields[i][1], kb(fields[i][2])))
end
h.close()
process.exit(0) -- don't wait for the test server's background loops
