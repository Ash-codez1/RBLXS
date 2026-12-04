--[[
	DataService  (ServerScriptService.Server.Services.DataService)
	Owns every player's saved profile on this server.

	• Loads with a session lock (Lib/SessionLock) inside UpdateAsync so two
	  sessions can never both write the same player's data (anti-duplication).
	  Every load gets its own session id, so a quick rejoin, even on the same
	  server, waits for the previous session's final save.
	• If another server still holds the lock (the player just came from it),
	  waits for it to finish saving and shows that on the loading screen. A
	  lock its server stopped refreshing (a crash) is taken over after
	  Config.SessionLockExpiry.
	• Never lets a player play on blank data when their real data didn't
	  load: they're told why and asked to rejoin. Data saved by a newer
	  version of the game is left untouched (no lock is taken on it).
	• Repairs wrong-typed values on load (DataTemplate.Upgrade) and anything
	  a DataStore can't store on save (TableUtil.Sanitize), with a warning,
	  instead of losing the save. Oversized saves trim old Life History.
	• Autosaves every Config.AutosaveInterval (this also refreshes the lock),
	  saves and releases on leave, retries a failed final save in the
	  background, and flushes everything in BindToClose (including players
	  whose load finishes while the server is closing; long retry waits are
	  skipped then, so everything fits in Roblox's 30-second window).
	• Saves requested while another save is running are merged into one.
	• Sends the owning client its data once, then only what changed
	  (Shared/Util/Delta), throttled. Nobody else ever gets it.
	• Falls back to an in-memory MockDataStore in Studio when API access is off.

	Other services must change data ONLY through DataService.Update(player, fn).
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared.Config)
local DataTemplate = require(Shared.Data.DataTemplate)
local Delta = require(Shared.Util.Delta)
local TableUtil = require(Shared.Util.TableUtil)
local Signal = require(Shared.Util.Signal)
local Net = require(Shared.Net)

local Lib = script.Parent.Parent.Lib
local SessionLock = require(Lib.SessionLock)
local MockDataStore = require(Lib.MockDataStore)

local DataService = {}
DataService.Priority = 0 -- initialised first; everything else depends on it

DataService.ProfileLoaded = Signal.new() -- (player, data)
DataService.ProfileReleasing = Signal.new() -- (player, data) fired before the final save
DataService.Changed = Signal.new() -- (player) after updates (batched with replication)
DataService.UsingMockStore = false

local JOB_ID = if game.JobId ~= "" then game.JobId else "Studio_" .. HttpService:GenerateGUID(false)

type Entry = {
	Data: any,
	Session: string,
	Saving: boolean,
	Releasing: boolean,
	Released: boolean,
	LockLost: boolean,
	ReplicationQueued: boolean,
	Sent: any?, -- what the client was last sent (see Replication)
	SentSeq: number?,
	LoadedAt: number,
	Generation: number, -- bumped by every Update
	SavedGeneration: number, -- the Generation the last successful save started from
	LastSaveOk: boolean,
	Warned: boolean,
}

-- A final save that failed and is being retried in the background.
type Release = { Data: any, Session: string, Name: string, Busy: boolean, Cancelled: boolean, Attempts: number }

local store: any = nil
local entries: { [Player]: Entry } = {}
local loading: { [Player]: boolean } = {}
local releases: { [number]: Release } = {}
local activeSaves = 0
local shuttingDown = false

local KICK_MESSAGES = {
	TooNew = "This server is running an older version of CHOOSE YOUR LIFE than your save. Please rejoin to play the newest version.",
	Locked = "Your last game is still saving. Please rejoin in a minute or two.",
	LoadFailed = "We couldn't reach Roblox's save servers to load your life safely. Please rejoin in a moment.",
	UpgradeFailed = "Your save couldn't be opened by this version of the game. It's safe and unchanged; please rejoin in a little while.",
}

local function keyFor(userId: number): string
	return Config.DataKeyPrefix .. userId
end

local function chooseStore()
	local realStore
	local ok, err = pcall(function()
		realStore = DataStoreService:GetDataStore(Config.DataStoreName)
		if RunService:IsStudio() then
			realStore:GetAsync("__studio_probe")
		end
	end)
	if ok then
		return realStore, false
	end
	warn("[DataService] DataStores unavailable (" .. tostring(err) .. "). Using in-memory MockDataStore: progress will NOT persist.")
	return MockDataStore.new(), true
end

local function waitForBudget(requestType: Enum.DataStoreRequestType)
	if DataService.UsingMockStore then
		return
	end
	local deadline = os.clock() + (if shuttingDown then 1 else 10)
	while DataStoreService:GetRequestBudgetForRequestType(requestType) < 1 and os.clock() < deadline do
		task.wait(0.5)
	end
end

-- Waits (up to 10 s) until Roblox allows another request of this type.
DataService.WaitForBudget = waitForBudget

local namedMocks = {}
-- Another DataStore by name (the trade ledger), with the same Studio fallback.
function DataService.GetStore(name: string)
	if DataService.UsingMockStore then
		namedMocks[name] = namedMocks[name] or MockDataStore.new()
		return namedMocks[name]
	end
	return DataStoreService:GetDataStore(name)
end

local function setStatus(player: Player, text: string)
	if player.Parent then
		Net.Fire("LoadStatus", player, text)
	end
end

-- ===== Load =====
-- Gives back a lock we took for a load that can't be used.
local function releaseLock(key: string, session: string)
	pcall(function()
		store:UpdateAsync(key, function(record)
			return (SessionLock.Release(record, session))
		end)
	end)
end

local function loadData(player: Player, session: string): (any, string?)
	local key = keyFor(player.UserId)
	local failures = 0
	local waited = 0
	while true do
		if shuttingDown then
			return nil, "ShuttingDown"
		end
		local status, loadedRecord, info
		waitForBudget(Enum.DataStoreRequestType.UpdateAsync)
		local ok, err = pcall(function()
			store:UpdateAsync(key, function(record)
				local newRecord, result, details = SessionLock.Acquire(record, JOB_ID, os.time(), Config.SessionLockExpiry, session, DataTemplate.CurrentVersion)
				status, loadedRecord, info = result, newRecord, details
				return newRecord
			end)
		end)

		if ok and status == SessionLock.Result.Acquired then
			if info and info.Corrupt then
				warn(("[DataService] %s's saved data couldn't be read. A copy was kept in their record (Corrupt) and they start fresh."):format(player.Name))
			end
			local data = loadedRecord.Data
			if data == nil then
				data = DataTemplate.NewProfile()
			end
			local okUpgrade, upgraded, reason, repaired = pcall(DataTemplate.Upgrade, data)
			if not okUpgrade or not upgraded then
				-- Give the lock straight back so they can rejoin without waiting for it to expire.
				warn(("[DataService] Couldn't upgrade %s's data: %s"):format(player.Name, tostring(if okUpgrade then reason else upgraded)))
				releaseLock(key, session)
				return nil, if okUpgrade then (reason or "UpgradeFailed") else "UpgradeFailed"
			end
			if repaired and #repaired > 0 then
				warn(("[DataService] Repaired %d value(s) in %s's data: %s"):format(#repaired, player.Name, table.concat(repaired, ", ", 1, math.min(#repaired, 8))))
			end
			return upgraded
		elseif ok and status == SessionLock.Result.TooNew then
			return nil, "TooNew"
		elseif ok and status == SessionLock.Result.Locked then
			-- Usually the server they just left is still saving; wait for it.
			if waited > Config.SessionLockExpiry + 60 then
				return nil, "Locked"
			end
			local remaining = math.max(0, Config.SessionLockExpiry - (info and info.LockAge or 0))
			setStatus(player, if remaining > 90 then ("Your last game is still saving… (this can take up to %d minutes after a server problem)"):format(math.ceil(remaining / 60)) else "Your last game is still saving…")
			local delay = math.min(Config.LockRetryDelay, math.max(0.1, remaining + 1))
			task.wait(delay)
			waited += delay
		else
			failures += 1
			warn(("[DataService] Load attempt %d for %s failed: %s"):format(failures, player.Name, tostring(err)))
			if failures >= Config.LoadRetries then
				return nil, "LoadFailed"
			end
			setStatus(player, "Having trouble reaching Roblox's save servers. Trying again…")
			task.wait(Config.LoadRetryDelay * failures)
		end
		if player.Parent == nil then
			return nil, "PlayerLeft"
		end
	end
end

-- ===== Save =====
-- JSON length of a value (what Roblox's size limit counts). 0 if it can't be measured.
local function encodedSize(value: any): number
	local ok, json = pcall(HttpService.JSONEncode, HttpService, value)
	return if ok and type(json) == "string" then #json else 0
end

-- A copy that a DataStore can store and that fits under Config.MaxSaveSize.
local function preparePayload(name: string, data: any, warnOnce: () -> boolean): (any, string?)
	local payload, problems = TableUtil.Sanitize(data)
	if #problems > 0 and warnOnce() then
		warn(("[DataService] Fixed %d value(s) that DataStores can't store in %s's data: %s"):format(#problems, name, table.concat(problems, ", ", 1, math.min(#problems, 8))))
	end
	local size = encodedSize(payload)
	if size > Config.MaxSaveSize then
		-- Never lose the whole save: drop the oldest Life History and trade log entries first.
		for _, listName in ipairs({ "LifeHistory", "TradeLog" }) do
			local list = payload[listName]
			while type(list) == "table" and #list > 0 and size > Config.MaxSaveSize do
				table.remove(list, 1)
				size = encodedSize(payload)
			end
		end
		warn(("[DataService] %s's data was too large to save; trimmed old history to %d characters."):format(name, size))
		if size > Config.MaxSaveSize then
			return nil, "TooLarge"
		end
	end
	return payload
end

-- Returns true when the write is confirmed.
local function writeData(userId: number, name: string, data: any, release: boolean, session: string, warnOnce: (() -> boolean)?): (boolean, string?)
	local payload, problem = preparePayload(name, data, warnOnce or function()
		return true
	end)
	if not payload then
		return false, problem
	end
	local key = keyFor(userId)

	for attempt = 1, Config.SaveRetries do
		local status
		waitForBudget(Enum.DataStoreRequestType.UpdateAsync)
		local ok, err = pcall(function()
			store:UpdateAsync(key, function(record)
				local newRecord, result = SessionLock.Write(record, JOB_ID, payload, os.time(), release, session)
				status = result
				return newRecord
			end)
		end)
		if ok and status == "Written" then
			return true
		elseif ok and status == "LockStolen" then
			return false, "LockStolen"
		end
		warn(("[DataService] Save attempt %d for %s failed: %s"):format(attempt, name, tostring(err)))
		if attempt < Config.SaveRetries then
			task.wait(if shuttingDown then 0.5 else 2 ^ attempt)
		end
	end
	return false, "SaveFailed"
end

--[[
	Saves one player's data. A save asked for while another is running waits
	for it; if a save that started after the request already covered every
	change, no extra write is made. `force` always writes (autosave keeps the
	lock fresh even when nothing changed).
]]
local function saveEntry(player: Player, release: boolean, force: boolean?): (boolean, string?)
	local entry = entries[player]
	if not entry or entry.LockLost then
		return false, "NotLoaded"
	end
	local wanted = entry.Generation
	while entry.Saving do
		task.wait()
	end
	if entry.Released or entry.LockLost then
		return entry.LastSaveOk and not entry.LockLost, if entry.LockLost then "LockStolen" else nil
	end
	if not release and not force and entry.LastSaveOk and entry.SavedGeneration >= wanted then
		return true
	end
	entry.Saving = true
	activeSaves += 1
	local generation = entry.Generation
	local ok, reason = writeData(player.UserId, player.Name, entry.Data, release, entry.Session, function()
		local first = not entry.Warned
		entry.Warned = true
		return first
	end)
	activeSaves -= 1
	entry.Saving = false
	entry.LastSaveOk = ok
	if ok then
		entry.SavedGeneration = generation
		entry.Released = release
	end

	if reason == "LockStolen" then
		entry.LockLost = true
		warn("[DataService] Another server took " .. player.Name .. "'s data; this server will stop saving it.")
		if player.Parent then
			player:Kick("Your game was opened on another server. Please rejoin.")
		end
	end
	return ok, reason
end

-- Keeps trying a failed final save in the background while this server runs.
local function retryRelease(userId: number, job: Release)
	if job.Cancelled or releases[userId] ~= job then
		return
	end
	job.Busy = true
	job.Attempts += 1
	local ok, reason = writeData(userId, job.Name, job.Data, true, job.Session)
	job.Busy = false
	if job.Cancelled or releases[userId] ~= job then
		return
	end
	if ok or reason == "LockStolen" or reason == "TooLarge" then
		releases[userId] = nil
		if ok then
			warn(("[DataService] Saved %s's data on retry %d."):format(job.Name, job.Attempts))
		end
	elseif job.Attempts < Config.ReleaseRetries and not shuttingDown then
		task.delay(Config.ReleaseRetryDelay, retryRelease, userId, job)
	else
		releases[userId] = nil
		warn(("[DataService] Gave up saving %s's last changes after %d retries."):format(job.Name, job.Attempts))
	end
end

-- ===== Replication =====
--[[
	What the owning client is allowed to see: everything except the receipt
	log and each life's RNG seed. The client gets it in two ways:
	• A full copy: whenever the client asks (GetData, which it does when its
	  scripts start), or pushed as DataSnapshot(data, seq) if it hasn't asked
	  within Config.FirstCopyFallback seconds of the profile loading.
	• DataPatch({ Seq, Ops }): after that, only what changed since the last
	  thing sent (Shared/Util/Delta). The server keeps a copy of what it last
	  sent (entry.Sent) to compare with. The client applies patches in Seq
	  order and asks for a fresh snapshot if one is missing.
]]
local function clientView(data)
	local view = table.clone(data)
	view.ProcessedReceipts = nil
	local slots = table.clone(data.Slots)
	for _, slotId in ipairs(DataTemplate.SlotIds) do
		local life = slots[slotId]
		if type(life) == "table" then
			life = table.clone(life)
			life.Seed = nil -- never reveal the RNG seed
			slots[slotId] = life
		end
	end
	view.Slots = slots
	return view
end

-- A full copy for the client. Also becomes the base later patches build on.
local function fullSnapshot(entry)
	local snapshot = TableUtil.DeepCopy(clientView(entry.Data))
	entry.Sent = snapshot -- never changed in place: Delta.Apply copies what it changes
	entry.SentSeq = (entry.SentSeq or 0) + 1
	return snapshot, entry.SentSeq
end

function DataService.Snapshot(player: Player)
	local entry = entries[player]
	if not entry then
		return nil
	end
	return TableUtil.DeepCopy(clientView(entry.Data))
end

local function sendChanges(player: Player, entry)
	if not entry.Sent then
		-- The client asks for its first full copy itself (GetData) as soon as
		-- its scripts start, so don't send a second one. If it hasn't asked
		-- after Config.FirstCopyFallback seconds, send one anyway.
		if os.clock() - entry.LoadedAt >= Config.FirstCopyFallback then
			Net.Fire("DataSnapshot", player, fullSnapshot(entry))
		end
		return
	end
	local ops = Delta.Diff(entry.Sent, clientView(entry.Data))
	if #ops == 0 then
		return
	end
	local sent = Delta.Apply(entry.Sent, ops)
	if not sent then -- can't happen (the ops were made from entry.Sent), but never send a broken patch
		Net.Fire("DataSnapshot", player, fullSnapshot(entry))
		return
	end
	entry.Sent = sent
	entry.SentSeq += 1
	Net.Fire("DataPatch", player, { Seq = entry.SentSeq, Ops = ops })
end

local function replicate(player: Player)
	local entry = entries[player]
	if not entry or entry.ReplicationQueued then
		return
	end
	entry.ReplicationQueued = true
	task.delay(Config.ReplicationThrottle, function()
		entry.ReplicationQueued = false
		if entries[player] == entry and player.Parent then
			DataService.Changed:Fire(player)
			sendChanges(player, entry)
		end
	end)
end

-- ===== Public API =====
function DataService.IsLoaded(player: Player): boolean
	return entries[player] ~= nil
end

-- Read-only access. Do NOT mutate the returned table; use Update.
function DataService.Get(player: Player)
	local entry = entries[player]
	return entry and entry.Data
end

function DataService.WaitForData(player: Player, timeout: number?)
	local deadline = os.clock() + (timeout or 30)
	while not entries[player] and player.Parent and os.clock() < deadline do
		task.wait(0.1)
	end
	return DataService.Get(player)
end

--[[
	The only way to change saved data. `mutator(data)` edits in place.
	Returns true + mutator's return value, or false if data isn't loaded.
	The mutator must not yield.
	All or nothing: if the mutator errors part-way, every change it made is
	undone (TableUtil.Rollback) before the error is passed on, so a bug can
	never leave half a reward or half a decision in someone's save.
]]
function DataService.Update(player: Player, mutator: (any) -> any)
	local entry = entries[player]
	if not entry or entry.Releasing then
		return false
	end
	local checkpoint = TableUtil.Checkpoint(entry.Data)
	local ok, result = xpcall(mutator, debug.traceback, entry.Data)
	if not ok then
		TableUtil.Rollback(checkpoint)
		warn(("[DataService] A change to %s's data failed and was undone: %s"):format(player.Name, tostring(result)))
		error("DataService.Update failed (changes undone)", 2)
	end
	entry.Generation += 1
	replicate(player)
	return true, result
end

-- The life in the player's active save slot, or nil if that slot is empty.
function DataService.GetActiveLife(player: Player)
	local data = DataService.Get(player)
	if not data then
		return nil
	end
	local life = data.Slots[data.ActiveSlot]
	return if type(life) == "table" then life else nil
end

-- Saves straight away (purchases, trades). Returns true once the write is confirmed.
function DataService.SaveNow(player: Player): boolean
	return (saveEntry(player, false))
end

-- ===== Lifecycle =====
local function onPlayerAdded(player: Player)
	if loading[player] or entries[player] then
		return
	end
	loading[player] = true
	local userId = player.UserId

	-- Rejoining this server while its last session's final save is still running: wait for it.
	local deadline = os.clock() + 30
	while releases[userId] and releases[userId].Busy and os.clock() < deadline do
		task.wait(0.1)
	end

	local data, reason, session
	local pending = releases[userId]
	local unsaved = false
	if pending and not pending.Busy then
		-- Their last session here couldn't save yet and still holds the lock: carry on with it.
		pending.Cancelled = true
		releases[userId] = nil
		data, session, unsaved = pending.Data, pending.Session, true
	else
		session = JOB_ID .. "/" .. HttpService:GenerateGUID(false)
		local okLoad, loaded, why = pcall(loadData, player, session)
		if okLoad then
			data, reason = loaded, why
		else
			warn("[DataService] Error while loading " .. player.Name .. ": " .. tostring(loaded))
			data, reason = nil, "LoadFailed"
		end
	end
	loading[player] = nil

	if not data then
		if reason ~= "PlayerLeft" and reason ~= "ShuttingDown" and player.Parent then
			warn("[DataService] Failed to load " .. player.Name .. ": " .. tostring(reason))
			player:Kick(KICK_MESSAGES[reason] or ("We couldn't load your life safely (" .. tostring(reason) .. "). Please rejoin in a moment."))
		end
		return
	end

	local entry: Entry = {
		Data = data,
		Session = session,
		Saving = false,
		Releasing = false,
		Released = false,
		LockLost = false,
		ReplicationQueued = false,
		LoadedAt = os.clock(),
		Generation = if unsaved then 1 else 0,
		SavedGeneration = 0,
		LastSaveOk = not unsaved,
		Warned = false,
	}
	entries[player] = entry

	if player.Parent == nil or shuttingDown then
		-- Left while loading, or the server is closing: release the lock we just took.
		entry.Releasing = true
		saveEntry(player, true)
		entries[player] = nil
		return
	end

	DataService.ProfileLoaded:Fire(player, data)
	task.delay(Config.FirstCopyFallback, function()
		if entries[player] == entry and player.Parent and not entry.Sent then
			sendChanges(player, entry)
		end
	end)
end

local function onPlayerRemoving(player: Player)
	local entry = entries[player]
	if not entry or entry.Releasing then
		return
	end
	DataService.ProfileReleasing:Fire(player, entry.Data)
	task.wait() -- let ProfileReleasing handlers (deferred) run their final edits
	entry.Releasing = true
	local userId = player.UserId
	local job: Release = { Data = entry.Data, Session = entry.Session, Name = player.Name, Busy = true, Cancelled = false, Attempts = 0 }
	releases[userId] = job
	local ok, reason = saveEntry(player, true)
	entries[player] = nil
	job.Busy = false
	if releases[userId] ~= job then
		return
	end
	if ok or entry.LockLost or reason == "LockStolen" or reason == "TooLarge" or reason == "NotLoaded" then
		releases[userId] = nil
	elseif not shuttingDown then
		warn(("[DataService] %s's final save failed (%s); retrying in the background."):format(player.Name, tostring(reason)))
		task.delay(Config.ReleaseRetryDelay, retryRelease, userId, job)
	end
end

local function onClose()
	shuttingDown = true
	local pending = 0
	local started = {}
	local function releaseLoaded()
		for player, entry in pairs(entries) do
			if not started[entry] and not entry.Releasing then
				started[entry] = true
				pending += 1
				task.spawn(function()
					onPlayerRemoving(player)
					pending -= 1
				end)
			end
		end
	end
	releaseLoaded()
	for userId, job in pairs(releases) do
		if not job.Busy then
			pending += 1
			task.spawn(function()
				retryRelease(userId, job)
				pending -= 1
			end)
		end
	end
	-- Wait for every save, and for loads still running (they release as soon as they finish).
	local deadline = os.clock() + 25
	while os.clock() < deadline do
		releaseLoaded()
		if pending == 0 and activeSaves == 0 and next(loading) == nil then
			break
		end
		task.wait(0.1)
	end
end

function DataService.Init()
	local chosen, isMock = chooseStore()
	store = chosen
	DataService.UsingMockStore = isMock
end

function DataService.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(onPlayerAdded, player)
	end
	game:BindToClose(onClose)

	Net.Handle("GetData", function(player)
		local data = DataService.WaitForData(player, 30)
		if not data then
			return false, "NotLoaded"
		end
		local entry = entries[player]
		if not entry then
			return false, "NotLoaded"
		end
		return true, fullSnapshot(entry)
	end)

	task.spawn(function()
		while not shuttingDown do
			task.wait(Config.AutosaveInterval)
			local i = 0
			for player, entry in pairs(entries) do
				if not entry.Releasing then
					-- Spread the writes out a little so they don't all hit at once.
					task.delay(i * 0.25, saveEntry, player, false, true)
					i += 1
				end
			end
		end
	end)
end

-- Exposed for tests only.
DataService._setStore = function(s, isMock)
	store = s
	DataService.UsingMockStore = isMock
end
DataService._releases = releases

return DataService
