--[[
	DataController  (StarterPlayerScripts.Client.Controllers.DataController)
	Holds the local player's latest copy of their data, sent by the server.
	The client copy is DISPLAY-ONLY: changing it changes nothing on the server.

	DataController.Changed:Connect(function(data, changed) ... end)
	  `changed` says which parts changed: a set of top-level keys plus
	  "Key.SubKey" for the second level (e.g. changed.Inventory,
	  changed["Slots.Slot1"]). It is nil when everything may have changed
	  (a full copy arrived), so treat nil as "redraw".
	DataController.Touches(changed, ...keys) -> true if any key changed (or changed is nil)
	DataController.ActiveLifeKey()  -> e.g. "Slots.Slot1", for Touches
	DataController.LifeChanged(changed) -> true if the active life (or which one is active) changed
	DataController.Get()            -> data or nil
	DataController.WaitForData()    -> data (yields until the first copy)
	DataController.GetActiveLife()  -> life table or nil

	How copies arrive (see DataService): one full DataSnapshot, then
	DataPatch messages with only what changed, numbered in order. A patch that
	arrives early waits for the ones before it; if one is still missing after
	a moment, a fresh full copy is fetched with GetData. Patches never change
	the old table in place, so code still holding an old copy sees old values.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared.Net)
local Delta = require(Shared.Util.Delta)
local Signal = require(Shared.Util.Signal)

local DataController = {}
DataController.Priority = 0
DataController.ResyncAfter = 2 -- seconds to wait for a missing patch before fetching a full copy

DataController.Changed = Signal.new() -- (data, changed?)
DataController.Loaded = Signal.new() -- () fired once

local current = nil
local seq = 0
local pending: { [number]: any } = {} -- patches that arrived before the one they follow
local resyncing = false
local gapSince: number? = nil

local function fire(changed)
	DataController.Changed:Fire(current, changed)
end

-- Applies waiting patches that are now next in line.
local function drain()
	while current do
		local nextPatch = pending[seq + 1]
		if not nextPatch then
			break
		end
		pending[seq + 1] = nil
		local newData, changed = Delta.Apply(current, nextPatch.Ops)
		if not newData then
			warn("[DataController] A data update didn't fit; fetching a fresh copy (" .. tostring(changed) .. ")")
			DataController.Resync()
			return
		end
		current, seq = newData, nextPatch.Seq
		fire(changed)
	end
	if next(pending) == nil then
		gapSince = nil
	elseif not gapSince then
		gapSince = os.clock()
		task.delay(DataController.ResyncAfter, function()
			if gapSince and os.clock() - gapSince >= DataController.ResyncAfter - 0.05 then
				DataController.Resync()
			end
		end)
	end
end

-- `fresh` = a copy we just asked for: always taken, and anything waiting is dropped.
local function set(data, newSeq, fresh: boolean?)
	if type(data) ~= "table" then
		return
	end
	if type(newSeq) == "number" then
		if current and newSeq <= seq and not fresh then
			return -- older than what we have
		end
		seq = newSeq
	end
	if fresh then
		table.clear(pending)
		gapSince = nil
	end
	for patchSeq in pairs(pending) do
		if patchSeq <= seq then
			pending[patchSeq] = nil
		end
	end
	local first = current == nil
	current = data
	fire(nil)
	if first then
		DataController.Loaded:Fire()
	end
	drain()
end

local function onPatch(patch)
	if type(patch) ~= "table" or type(patch.Seq) ~= "number" or type(patch.Ops) ~= "table" then
		return
	end
	if current and patch.Seq <= seq then
		return -- already have it (it came inside a full copy)
	end
	pending[patch.Seq] = patch
	if current then
		drain()
	end
end

-- Fetches a full copy from the server (one request at a time).
function DataController.Resync()
	if resyncing then
		return
	end
	resyncing = true
	gapSince = nil
	task.spawn(function()
		local ok, data, newSeq = Net.Invoke("GetData")
		resyncing = false
		if ok then
			set(data, newSeq, true)
		end
	end)
end

function DataController.Touches(changed, ...): boolean
	if changed == nil then
		return true
	end
	for i = 1, select("#", ...) do
		local key = select(i, ...)
		if key ~= nil and changed[key] then
			return true
		end
	end
	return false
end

function DataController.ActiveLifeKey(): string?
	return current and current.ActiveSlot and ("Slots." .. tostring(current.ActiveSlot)) or nil
end

function DataController.LifeChanged(changed): boolean
	return DataController.Touches(changed, "ActiveSlot", DataController.ActiveLifeKey())
end

function DataController.Get()
	return current
end

-- The number of the last patch applied (for tests).
function DataController.Seq(): number
	return seq
end

function DataController.WaitForData()
	if current then
		return current
	end
	DataController.Loaded:Wait()
	return current
end

function DataController.GetActiveLife()
	if not current then
		return nil
	end
	local life = current.Slots[current.ActiveSlot]
	return if type(life) == "table" then life else nil
end

function DataController.Init() end

function DataController.Start()
	Net.OnEvent("DataSnapshot", set)
	Net.OnEvent("DataPatch", onPatch)
	-- Also ask directly, in case the first copy arrived before we connected.
	for attempt = 1, 5 do
		if current then
			return
		end
		local ok, data, newSeq = Net.Invoke("GetData")
		if ok then
			set(data, newSeq)
			return
		end
		task.wait(attempt)
	end
	if not current then
		warn("[DataController] Could not fetch data from server")
	end
end

return DataController
