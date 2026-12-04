--[[
	Phase 10: saving, loading and security. Called from tests/run.luau.
	  • everything a player has survives leaving and rejoining another server
	  • several players at once never touch each other's data
	  • every remote survives garbage arguments without errors
]]

local task = require("@lune/task")
local serde = require("@lune/serde")

return function(H)
	local test, eq, ok, section = H.test, H.eq, H.ok, H.section
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")

	local function boot(jobId: string, store, extra)
		local options = extra or {}
		options.Quiet = true
		options.JobId = jobId
		options.DataStoreService = options.DataStoreService
			or {
				GetDataStore = function()
					return store
				end,
				GetRequestBudgetForRequestType = function()
					return 100
				end,
			}
		local server = H.new(options)
		server.run("ServerScriptService.Server.Main")
		task.wait(0.05)
		return server
	end

	local function invoke(server, name, player, ...)
		return server.remote(name).OnServerInvoke(player, ...)
	end

	-- Differences between two values as a list of paths ("Slots.Slot1.Age: 12 ~= 13").
	local function diff(a, b, path, out)
		out = out or {}
		path = path or "root"
		if type(a) ~= "table" or type(b) ~= "table" then
			if a ~= b and not (a ~= a and b ~= b) then
				table.insert(out, ("%s: %s ~= %s"):format(path, tostring(a), tostring(b)))
			end
			return out
		end
		for k, v in pairs(a) do
			diff(v, b[k], path .. "." .. tostring(k), out)
		end
		for k, v in pairs(b) do
			if a[k] == nil then
				diff(nil, v, path .. "." .. tostring(k), out)
			end
		end
		return out
	end

	-- Plays the active life until `stop(outcome)` is true (or 60 decisions).
	local function play(LS, player, stop)
		for _ = 1, 60 do
			local okS, scenario = LS.GetScenario(player)
			if not okS then
				return nil
			end
			local pick
			for _, choice in ipairs(scenario.Choices) do
				if not choice.Locked then
					pick = choice
					break
				end
			end
			local okC, outcome = LS.MakeChoice(player, scenario.Id, pick.Id)
			assert(okC, "MakeChoice failed: " .. tostring(outcome))
			if stop(outcome) then
				return outcome
			end
		end
		return nil
	end

	-- ==================================================================
	section("Phase 10: saving and loading everything")
	local store = MockDataStore.new()
	local serverA = boot("save-A", store)
	local LS = serverA.require("ServerScriptService.Server.Services.LifeService")
	local DS = serverA.require("ServerScriptService.Server.Services.DataService")
	local TU = serverA.require("ReplicatedStorage.Shared.Util.TableUtil")
	local Catalog = serverA.require("ReplicatedStorage.Shared.Data.Catalog")
	local Config = serverA.require("ReplicatedStorage.Shared.Config")
	local saver = serverA.addPlayer(7001, "Saver")
	task.wait(0.1)

	local cheapest = nil
	for _, item in ipairs(Catalog.Items) do
		if Catalog.IsTradable(item) and (not cheapest or item.Price < cheapest.Price) then
			cheapest = item
		end
	end

	local before = nil
	test("A real playthrough fills every kind of saved data", function()
		ok((invoke(serverA, "StartNewLife", saver, "Slot1", "Robin", false)), "first life started")
		local final = play(LS, saver, function(o)
			return o.LifeCompleted
		end)
		ok(final and final.LifeCompleted, "first life completed")
		ok((invoke(serverA, "StartNewLife", saver, "Slot2", "Robin Again", false, "HeadStart")), "reborn with a Legacy perk")
		local reveal = play(LS, saver, function(o)
			return o.StageCompleted
		end)
		ok(reveal and reveal.Reveal, "a Life Reveal in the current life")
		play(LS, saver, function()
			return true
		end) -- one more decision into the next stage
		local okBuy, why = invoke(serverA, "ShopBuy", saver, cheapest.Id)
		ok(okBuy, "bought " .. cheapest.Id .. " " .. tostring(why))
		ok((invoke(serverA, "ShopEquip", saver, cheapest.Id)), "equipped")
		ok((invoke(serverA, "UpdateSettings", saver, { MusicVolume = 0.2, ReduceAnimations = true, Graphics = "Low" })), "settings")
		ok((invoke(serverA, "UpdatePrivacy", saver, { ShareHistory = "Nobody" })), "privacy")
		ok((invoke(serverA, "ClaimDaily", saver)), "daily reward")
		task.wait(0.4) -- achievements and challenges are evaluated after changes

		local d = DS.Get(saver)
		local life = d.Slots.Slot2
		eq(d.ActiveSlot, "Slot2")
		ok(life.Age > 5 and life.Stage == 2, "current age and stage")
		ok(#life.Decisions >= 7, "decisions made")
		ok(#life.Story > 0, "life story")
		ok(#life.Reveals >= 1, "Life Reveal history")
		eq(life.Legacy, "HeadStart")
		eq(#d.LifeHistory, 1, "previous completed life")
		ok(d.Inventory.Owned[cheapest.Id] and d.Inventory.Equipped[cheapest.Slot] == cheapest.Id, "inventory and purchase")
		ok(next(d.Achievements) ~= nil, "achievements")
		eq(d.Settings.MusicVolume, 0.2)
		eq(d.Privacy.ShareHistory, "Nobody")
		ok(d.Daily.Streak == 1 and d.Lifetime.LivesCompleted == 1, "streak and lifetime totals")
		before = TU.DeepCopy(d)
	end)

	test("Leaving saves it all; rejoining on another server brings back exactly the same data", function()
		serverA.removePlayer(saver)
		task.wait(0.2)
		local record = store:GetAsync("Player_7001")
		eq(record.Lock, nil, "lock released on leave")
		local good, problem = TU.IsSerializable(record)
		ok(good, "the saved record is valid for DataStores: " .. tostring(problem))
		ok(#serde.encode("json", record) < 4194304, "under the 4 MB DataStore limit")

		local serverB = boot("save-B", store)
		local DSB = serverB.require("ServerScriptService.Server.Services.DataService")
		local again = serverB.addPlayer(7001, "Saver")
		task.wait(0.4)
		local after = DSB.Get(again)
		ok(after, "loaded on the new server")
		local differences = diff(before, after)
		eq(#differences, 0, "identical after rejoining:\n  " .. table.concat(differences, "\n  "))
		eq(after.Slots.Slot2.Name, "Robin Again")
		eq(store:GetAsync("Player_7001").Lock.JobId, "save-B", "the new server holds the lock")
		serverB.close()
		eq(store:GetAsync("Player_7001").Lock, nil, "server shutdown released it")
	end)

	-- ==================================================================
	section("Phase 10: safe loading and saving")
	-- A server sharing `lockStore`, with Config values changed for faster tests.
	local function bootWith(jobId: string, lockStore, overrides)
		local server = boot(jobId, lockStore)
		local config = server.require("ReplicatedStorage.Shared.Config")
		for key, value in pairs(overrides or {}) do
			config[key] = value
		end
		return server, server.require("ServerScriptService.Server.Services.DataService")
	end
	local DT = serverA.require("ReplicatedStorage.Shared.Data.DataTemplate")
	local function savedProfile(coins)
		local profile = DT.NewProfile()
		profile.Coins = coins
		return profile
	end

	test("The mock DataStore refuses what Roblox refuses", function()
		local mock = MockDataStore.new()
		local function rejects(code, fn)
			local okCall, err = pcall(fn)
			ok(not okCall and tostring(err):find(code, 1, true), code .. ": " .. tostring(err))
		end
		rejects("104", function()
			mock:SetAsync("k", { Coins = 0 / 0 })
		end)
		rejects("104", function()
			mock:SetAsync("k", { 1, x = 2 })
		end)
		rejects("104", function()
			mock:SetAsync("k", { [1] = "a", [3] = "c" })
		end)
		rejects("104", function()
			mock:SetAsync("k", { Name = "\255bad" })
		end)
		rejects("104", function()
			mock:SetAsync("k", { Pos = H.Datatypes.Vector3.new(1, 2, 3) })
		end)
		rejects("102", function()
			mock:SetAsync(("k"):rep(51), 1)
		end)
		rejects("105", function()
			mock:SetAsync("k", { Big = ("x"):rep(4194304) })
		end)
		mock:SetAsync("k", { 1, 2, { Name = "ok", Coins = 5 } })
		eq(mock:GetAsync("k")[3].Coins, 5, "valid data is stored")
	end)

	test("A save made by a newer version of the game is left alone (no lock taken)", function()
		local lockStore = MockDataStore.new()
		local newer = savedProfile(5)
		newer.Version = DT.CurrentVersion + 1
		lockStore:SetAsync("Player_7401", { Data = newer })
		local server, DSx = bootWith("newer", lockStore)
		local p = server.addPlayer(7401, "Future")
		task.wait(0.2)
		eq(DSx.Get(p), nil, "not loaded")
		ok(p.KickedWith and p.KickedWith:find("older version", 1, true), tostring(p.KickedWith))
		local record = lockStore:GetAsync("Player_7401")
		eq(record.Lock, nil, "no lock left behind")
		eq(record.Data.Version, DT.CurrentVersion + 1, "data untouched")
		server.close()
	end)

	test("Unreadable data is kept aside and the player starts fresh", function()
		local lockStore = MockDataStore.new()
		lockStore:SetAsync("Player_7402", "this is not a profile")
		lockStore:SetAsync("Player_7403", { Data = 12345 })
		local server, DSx = bootWith("corrupt", lockStore)
		local a = server.addPlayer(7402, "Broken1")
		local b = server.addPlayer(7403, "Broken2")
		task.wait(0.2)
		ok(DSx.Get(a) and DSx.Get(b), "both can play")
		eq(DSx.Get(a).Coins, Config.StartingCoins, "fresh profile")
		ok(DSx.SaveNow(a) and DSx.SaveNow(b))
		eq(lockStore:GetAsync("Player_7402").Corrupt.Value, "this is not a profile", "the old value is kept")
		eq(lockStore:GetAsync("Player_7403").Corrupt.Value, 12345)
		eq(lockStore:GetAsync("Player_7402").Data.Version, DT.CurrentVersion)
		server.close()
	end)

	test("Values of the wrong type are repaired on load; Coins can't be negative or fractional", function()
		local lockStore = MockDataStore.new()
		local profile = savedProfile(0)
		profile.Coins = "lots"
		profile.Settings.MusicVolume = "loud"
		profile.Lifetime = 7
		profile.Slots.Slot1 = DT.NewLife("Typo", 9)
		profile.Slots.Slot1.Money = "a million"
		profile.Slots.Slot1.Stats = "great"
		lockStore:SetAsync("Player_7404", { Data = profile })
		local other = savedProfile(-50.5)
		lockStore:SetAsync("Player_7405", { Data = other })
		local server, DSx = bootWith("repair", lockStore)
		local p = server.addPlayer(7404, "Typo")
		local q = server.addPlayer(7405, "Negative")
		task.wait(0.2)
		local d = DSx.Get(p)
		eq(d.Coins, Config.StartingCoins)
		eq(d.Settings.MusicVolume, DT.DefaultSettings.MusicVolume)
		eq(type(d.Lifetime), "table")
		eq(d.Lifetime.LivesStarted, 0)
		eq(d.Slots.Slot1.Name, "Typo", "the life itself is kept")
		eq(d.Slots.Slot1.Money, Config.StartingMoney)
		eq(type(d.Slots.Slot1.Stats), "table")
		eq(d.Slots.Slot1.Stats.Happiness, Config.StatStart)
		eq(DSx.Get(q).Coins, 0)
		server.close()
	end)

	test("Waiting for another server to finish saving, then loading what it saved", function()
		local lockStore = MockDataStore.new()
		lockStore:SetAsync("Player_7406", { Data = savedProfile(1234), Lock = { JobId = "server-X", Session = "server-X/1", Time = os.time() } })
		local server, DSx = bootWith("waiter", lockStore, { LockRetryDelay = 0.2 })
		local p = server.addPlayer(7406, "Hopper")
		task.wait(0.5)
		eq(DSx.Get(p), nil, "doesn't load while the other server holds the lock")
		local statuses = {}
		for _, f in ipairs(server.remote("LoadStatus").Fired) do
			if f.Player == p then
				table.insert(statuses, f.Args[1])
			end
		end
		ok(#statuses > 0 and statuses[1]:find("still saving", 1, true), "the loading screen says why")
		-- The other server finishes its final save.
		lockStore:UpdateAsync("Player_7406", function(record)
			record.Lock = nil
			record.Data.Coins = 4321
			return record
		end)
		task.wait(0.6)
		ok(DSx.Get(p), "loaded once released")
		eq(DSx.Get(p).Coins, 4321, "with the other server's final save")
		eq(lockStore:GetAsync("Player_7406").Lock.JobId, "waiter")
		server.close()
	end)

	test("A lock left by a crashed server is taken over once it expires", function()
		local lockStore = MockDataStore.new()
		lockStore:SetAsync("Player_7407", { Data = savedProfile(77), Lock = { JobId = "crashed", Session = "crashed/1", Time = os.time() } })
		local server, DSx = bootWith("rescuer", lockStore, { LockRetryDelay = 0.2, SessionLockExpiry = 2 })
		local p = server.addPlayer(7407, "Survivor")
		local deadline = os.clock() + 6
		while not DSx.Get(p) and os.clock() < deadline do
			task.wait(0.1)
		end
		ok(DSx.Get(p), "loaded after the lock expired")
		eq(DSx.Get(p).Coins, 77)
		eq(p.KickedWith, nil)
		server.close()
	end)

	test("A quick rejoin on the same server waits for the last session's final save", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("rejoin", lockStore)
		local p = server.addPlayer(7408, "Bouncer")
		task.wait(0.2)
		ok(DSx.SaveNow(p))
		-- The final save is slow and the next request is fast, so on a real
		-- server the rejoin's load could be answered before the save lands.
		local calls = 0
		lockStore.Latency = function(method)
			if method ~= "UpdateAsync" then
				return 0
			end
			calls += 1
			return if calls == 1 then 0.6 else 0.02
		end
		DSx.Update(p, function(d)
			d.Coins = 4242
		end)
		server.removePlayer(p)
		task.wait(0.05)
		local again = server.addPlayer(7408, "Bouncer")
		local deadline = os.clock() + 5
		while not DSx.Get(again) and os.clock() < deadline do
			task.wait(0.05)
		end
		lockStore.Latency = 0
		ok(DSx.Get(again), "loaded")
		eq(DSx.Get(again).Coins, 4242, "nothing from the last session was lost")
		server.close()
		eq(lockStore:GetAsync("Player_7408").Data.Coins, 4242)
	end)

	test("A server that lost its lock can never overwrite newer data", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("loser", lockStore)
		local p = server.addPlayer(7409, "Stale")
		local q = server.addPlayer(7410, "Stale2")
		task.wait(0.2)
		ok(DSx.SaveNow(p) and DSx.SaveNow(q), "first saves")
		-- Another session took over p, and another one saved and released q.
		lockStore:UpdateAsync("Player_7409", function(record)
			record.Lock = { JobId = "other", Session = "other/1", Time = os.time() }
			record.Data.Coins = 999
			return record
		end)
		lockStore:UpdateAsync("Player_7410", function(record)
			record.Lock = nil
			record.Data.Coins = 555
			return record
		end)
		DSx.Update(p, function(d)
			d.Coins = 1
		end)
		DSx.Update(q, function(d)
			d.Coins = 1
		end)
		eq(DSx.SaveNow(p), false)
		eq(DSx.SaveNow(q), false)
		eq(lockStore:GetAsync("Player_7409").Data.Coins, 999, "newer data kept")
		eq(lockStore:GetAsync("Player_7410").Data.Coins, 555, "newer data kept (lock already released)")
		ok(p.KickedWith and q.KickedWith, "both told to rejoin")
		server.close()
		eq(lockStore:GetAsync("Player_7409").Data.Coins, 999, "and not on shutdown either")
	end)

	test("A failed final save keeps retrying in the background until it lands", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("retry", lockStore, { SaveRetries = 1, ReleaseRetryDelay = 0.2 })
		local p = server.addPlayer(7411, "Patient")
		task.wait(0.2)
		ok(DSx.SaveNow(p), "first save")
		DSx.Update(p, function(d)
			d.Coins = 777
		end)
		lockStore.Fail = function(method)
			return if method == "UpdateAsync" then "503: DataStore is down" else nil
		end
		server.removePlayer(p)
		task.wait(0.3)
		ok(lockStore:GetAsync("Player_7411").Data.Coins ~= 777, "the first try failed")
		ok(DSx._releases[7411], "and is waiting to retry")
		lockStore.Fail = nil
		task.wait(0.6)
		local record = lockStore:GetAsync("Player_7411")
		eq(record.Data.Coins, 777, "saved on a retry")
		eq(record.Lock, nil, "and released")
		eq(DSx._releases[7411], nil)
		server.close()
	end)

	test("Rejoining the same server after a failed final save carries on with the unsaved data", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("adopt", lockStore, { SaveRetries = 1, ReleaseRetryDelay = 0.3, ReleaseRetries = 50 })
		local p = server.addPlayer(7412, "Unlucky")
		task.wait(0.2)
		DSx.Update(p, function(d)
			d.Coins = 888
		end)
		lockStore.Fail = function(method)
			return if method == "UpdateAsync" then "503: DataStore is down" else nil
		end
		server.removePlayer(p)
		task.wait(0.2)
		local again = server.addPlayer(7412, "Unlucky")
		task.wait(0.3)
		ok(DSx.Get(again), "plays straight away, even with DataStores down")
		eq(DSx.Get(again).Coins, 888, "with the changes that weren't saved yet")
		lockStore.Fail = nil
		ok(DSx.SaveNow(again), "saves once DataStores recover")
		eq(lockStore:GetAsync("Player_7412").Data.Coins, 888)
		server.close()
		eq(lockStore:GetAsync("Player_7412").Lock, nil)
	end)

	test("Several saves asked for at once are merged into one write", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("merge", lockStore)
		local p = server.addPlayer(7413, "Spender")
		task.wait(0.2)
		lockStore.Latency = 0.2
		DSx.Update(p, function(d)
			d.Coins += 1
		end)
		local writes = lockStore.Writes
		local results = {}
		for i = 1, 5 do
			task.spawn(function()
				results[i] = DSx.SaveNow(p)
			end)
		end
		local deadline = os.clock() + 5
		while #results < 5 and os.clock() < deadline do
			task.wait(0.05)
		end
		lockStore.Latency = 0
		for i = 1, 5 do
			eq(results[i], true, "save " .. i .. " confirmed")
		end
		ok(lockStore.Writes - writes <= 2, ("%d writes for 5 saves"):format(lockStore.Writes - writes))
		server.close()
	end)

	test("Values a DataStore can't hold are fixed instead of losing the save", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("sanitize", lockStore)
		local p = server.addPlayer(7414, "Buggy")
		task.wait(0.2)
		DSx.Update(p, function(d)
			d.Coins = 321
			d.Lifetime.Broken = 0 / 0
			d.Lifetime.Callback = function() end
			d.Inventory.Owned[5] = true
		end)
		ok(DSx.SaveNow(p), "saved anyway")
		local record = lockStore:GetAsync("Player_7414")
		eq(record.Data.Coins, 321, "the rest of the save is there")
		eq(record.Data.Lifetime.Broken, 0)
		eq(record.Data.Lifetime.Callback, nil)
		eq(record.Data.Inventory.Owned["5"], true)
		server.close()
	end)

	test("An oversized save trims the oldest Life History instead of failing", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("trim", lockStore, { MaxSaveSize = 60000 })
		local p = server.addPlayer(7415, "Storyteller")
		task.wait(0.2)
		DSx.Update(p, function(d)
			for i = 1, 30 do
				table.insert(d.LifeHistory, { Id = i, Name = "Life " .. i, Story = ("words "):rep(800) })
			end
		end)
		ok(DSx.SaveNow(p), "saved")
		local history = lockStore:GetAsync("Player_7415").Data.LifeHistory
		ok(#history > 0 and #history < 30, "trimmed to " .. #history)
		eq(history[#history].Id, 30, "newest lives kept")
		server.close()
	end)

	test("Server shutdown saves every player at the same time", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("shutdown", lockStore)
		local players = {}
		for i = 1, 8 do
			players[i] = server.addPlayer(7420 + i, "Leaver" .. i)
		end
		task.wait(0.3)
		for i, p in ipairs(players) do
			DSx.Update(p, function(d)
				d.Coins = 1000 + i
			end)
		end
		lockStore.Latency = 0.5
		local started = os.clock()
		server.close()
		local took = os.clock() - started
		lockStore.Latency = 0
		ok(took < 4, ("all saved in %.1f s"):format(took))
		for i = 1, 8 do
			local record = lockStore:GetAsync("Player_" .. (7420 + i))
			eq(record.Data.Coins, 1000 + i)
			eq(record.Lock, nil)
		end
	end)

	test("Shutdown waits for a load that's still running, then gives its lock back", function()
		local lockStore = MockDataStore.new()
		local server, DSx = bootWith("closing-load", lockStore)
		lockStore.Latency = function(method)
			return if method == "UpdateAsync" then 0.6 else 0
		end
		local p = server.addPlayer(7440, "LateArrival")
		task.wait(0.1) -- the load is waiting for the DataStore
		local started = os.clock()
		server.close()
		lockStore.Latency = 0
		ok(os.clock() - started < 5, "closed in time")
		eq(DSx.Get(p), nil, "never started playing")
		eq(p.KickedWith, nil, "and wasn't kicked with an error")
		local record = lockStore:GetAsync("Player_7440")
		ok(record ~= nil, "the load had taken the lock")
		eq(record.Lock, nil, "and shutdown gave it back, so the next server doesn't wait")
	end)

	test("Shutdown stops a load that's waiting for another server's lock (no kick, nothing taken)", function()
		local lockStore = MockDataStore.new()
		lockStore:SetAsync("Player_7441", { Data = savedProfile(5), Lock = { JobId = "other", Session = "other/1", Time = os.time() } })
		local server, DSx = bootWith("closing-wait", lockStore, { LockRetryDelay = 0.2 })
		local p = server.addPlayer(7441, "Waiting")
		task.wait(0.3)
		local started = os.clock()
		server.close()
		ok(os.clock() - started < 3, "didn't hold up the shutdown")
		eq(DSx.Get(p), nil)
		eq(p.KickedWith, nil)
		eq(lockStore:GetAsync("Player_7441").Lock.JobId, "other", "the other server's lock is untouched")
	end)

	test("A save this version can't upgrade is left unchanged, the lock is given back, and the player is told", function()
		local lockStore = MockDataStore.new()
		lockStore:SetAsync("Player_7442", { Data = savedProfile(4242) })
		local server, DSx = bootWith("upgrade-fails", lockStore)
		local DTx = server.require("ReplicatedStorage.Shared.Data.DataTemplate")
		local version = DTx.CurrentVersion
		DTx.Migrations[version] = function()
			error("a bug in the new migration")
		end
		DTx.CurrentVersion = version + 1
		local p = server.addPlayer(7442, "Upgrader")
		task.wait(0.3)
		DTx.CurrentVersion = version
		DTx.Migrations[version] = nil
		eq(DSx.Get(p), nil, "not loaded")
		ok(p.KickedWith and p.KickedWith:find("safe and unchanged", 1, true), "told the save is safe: " .. tostring(p.KickedWith))
		local record = lockStore:GetAsync("Player_7442")
		eq(record.Lock, nil, "lock given back straight away")
		eq(record.Data.Coins, 4242)
		eq(record.Data.Version, version, "the stored data wasn't changed")
		server.removePlayer(p)
		local again = server.addPlayer(7442, "Upgrader")
		task.wait(0.3)
		ok(DSx.Get(again), "loads normally once the game is fixed")
		eq(DSx.Get(again).Coins, 4242)
		server.close()
	end)

	-- ==================================================================
	section("Phase 10: changes and purchases are all or nothing")
	test("A change that fails part-way is undone completely", function()
		local undoStore = MockDataStore.new()
		local server, DSx = bootWith("undo", undoStore)
		local p = server.addPlayer(7450, "Careful")
		task.wait(0.2)
		local d = DSx.Get(p)
		local coins, inventory, owned = d.Coins, d.Inventory, d.Inventory.Owned
		local okCall, err = pcall(DSx.Update, p, function(data)
			data.Coins += 1000
			data.Inventory.Owned.Pet_Dog = true
			data.Lifetime.CoinsBought += 5
			data.Surprise = { 1, 2, 3 }
			data.Inventory = { Owned = {}, Equipped = {} }
			error("a bug half-way through a reward")
		end)
		eq(okCall, false, "the error still reaches the caller")
		ok(tostring(err):find("undone", 1, true), tostring(err))
		local after = DSx.Get(p)
		eq(after.Coins, coins, "no half reward")
		eq(after.Surprise, nil)
		ok(after.Inventory == inventory and after.Inventory.Owned == owned, "the same tables are back (other code may hold them)")
		eq(after.Inventory.Owned.Pet_Dog, nil)
		ok(DSx.SaveNow(p))
		eq(undoStore:GetAsync("Player_7450").Data.Coins, coins, "and nothing of it was saved")
		ok((DSx.Update(p, function(data)
			data.Coins += 1
		end)), "later changes work as normal")
		eq(DSx.Get(p).Coins, coins + 1)
		server.close()
	end)

	test("A purchase that arrives while the player is leaving waits for their next visit", function()
		local leaveStore = MockDataStore.new()
		local server, DSx = bootWith("leaving", leaveStore)
		local Monetisation = server.require("ReplicatedStorage.Shared.Data.Monetisation")
		local Market = server.game:GetService("MarketplaceService")
		Monetisation.Products[1].Id = 111
		local pack = Monetisation.Products[1].Coins
		local function receipt(id)
			return Market.ProcessReceipt({ PurchaseId = id, PlayerId = 7451, ProductId = 111, CurrencySpent = 99 })
		end
		local Granted, NotYet = H.Enum.ProductPurchaseDecision.PurchaseGranted, H.Enum.ProductPurchaseDecision.NotProcessedYet
		local p = server.addPlayer(7451, "Buyer")
		task.wait(0.2)
		eq(receipt("lv-1"), Granted, "a normal purchase")
		local coins = DSx.Get(p).Coins
		leaveStore.Latency = function(method)
			return if method == "UpdateAsync" then 0.5 else 0
		end
		server.game:GetService("Players").PlayerRemoving:Fire(p) -- the final save starts; they're still listed
		task.wait(0.1)
		eq(receipt("lv-2"), NotYet, "a new purchase isn't added to a save that's already being written")
		eq(DSx.Get(p).Coins, coins, "nothing was added")
		eq(receipt("lv-1"), Granted, "a retry of an earlier one is confirmed once the final save lands")
		p.Parent = nil
		leaveStore.Latency = 0
		task.wait(0.1)
		local saved = leaveStore:GetAsync("Player_7451")
		eq(saved.Data.Coins, coins)
		eq(saved.Lock, nil, "released")
		ok(table.find(saved.Data.ProcessedReceipts, "lv-1") and not table.find(saved.Data.ProcessedReceipts, "lv-2"), "only the first receipt was used")
		local again = server.addPlayer(7451, "Buyer")
		task.wait(0.2)
		eq(receipt("lv-2"), Granted, "Roblox asks again on the next visit, and it's granted then")
		eq(DSx.Get(again).Coins, coins + pack, "exactly once")
		eq(receipt("lv-2"), Granted)
		eq(DSx.Get(again).Coins, coins + pack, "still once")
		server.close()
	end)

	-- ==================================================================
	section("Phase 10: multiplayer data separation")
	test("Five players playing at once only ever change their own data", function()
		local sepStore = MockDataStore.new()
		local server = boot("sep-A", sepStore)
		local LS2 = server.require("ServerScriptService.Server.Services.LifeService")
		local DS2 = server.require("ServerScriptService.Server.Services.DataService")
		local players = {}
		for i = 1, 5 do
			players[i] = server.addPlayer(7100 + i, "Sep" .. i)
		end
		task.wait(0.2)
		for _, p in ipairs(players) do
			invoke(server, "GetData", p) -- what each client does first; patches follow
		end
		local finished = 0
		for i, p in ipairs(players) do
			task.spawn(function()
				local okStart, why = invoke(server, "StartNewLife", p, "Slot1", "Sep Life " .. i, false)
				assert(okStart, tostring(why))
				for _ = 1, i do
					play(LS2, p, function()
						return true
					end)
					task.wait()
				end
				invoke(server, "UpdateSettings", p, { MusicVolume = i / 10 })
				finished += 1
			end)
		end
		local deadline = os.clock() + 10
		while finished < 5 and os.clock() < deadline do
			task.wait(0.05)
		end
		eq(finished, 5, "everyone finished")
		task.wait(0.3)

		for i, p in ipairs(players) do
			local d = DS2.Get(p)
			eq(d.Slots.Slot1.Name, "Sep Life " .. i, "own life")
			eq(#d.Slots.Slot1.Decisions, i, "only their own decisions")
			eq(d.Settings.MusicVolume, i / 10, "own settings")
			-- Everything sent to this client is about this player only.
			for _, remoteName in ipairs({ "DataSnapshot", "DataPatch" }) do
				for _, f in ipairs(server.remote(remoteName).Fired) do
					if f.Player == p and type(f.Args[1]) == "table" then
						local json = serde.encode("json", f.Args[1])
						for j = 1, 5 do
							if j ~= i then
								ok(not json:find("Sep Life " .. j, 1, true), ("player %d never receives player %d's data"):format(i, j))
							end
						end
					end
				end
			end
		end
		local seen = 0
		for _, remoteName in ipairs({ "DataSnapshot", "DataPatch" }) do
			for _, f in ipairs(server.remote(remoteName).Fired) do
				seen += 1
				ok(f.Player ~= "ALL", "data is never broadcast")
			end
		end
		ok(seen >= 5, "every player was sent their data (" .. seen .. " messages)")
		server.close()
		for i = 1, 5 do
			local record = sepStore:GetAsync("Player_" .. (7100 + i))
			eq(record.Data.Slots.Slot1.Name, "Sep Life " .. i, "saved under their own key")
			eq(#record.Data.Slots.Slot1.Decisions, i)
		end
	end)

	test("Remotes pointed at another player's ids or objects can't change that player's data", function()
		local victimStore = MockDataStore.new()
		local server = boot("sep-B", victimStore)
		local DS3 = server.require("ServerScriptService.Server.Services.DataService")
		local TU3 = server.require("ReplicatedStorage.Shared.Util.TableUtil")
		local Definitions = server.require("ReplicatedStorage.Shared.Net.RemoteDefinitions")
		local attacker = server.addPlayer(7201, "Attacker")
		local victim = server.addPlayer(7202, "Victim")
		task.wait(0.2)
		ok((invoke(server, "StartNewLife", victim, "Slot1", "Victim Life", false)), "victim's life")
		ok((invoke(server, "StartNewLife", attacker, "Slot1", "Attacker Life", false)), "attacker's life")
		task.wait(0.3) -- let achievement and challenge checks settle first
		local victimLife = DS3.GetActiveLife(victim)
		local victimPerson = victimLife.People[1].Id
		local saved = {}
		for name, def in pairs(Definitions.Functions) do
			saved[name] = def.RateLimit
			def.RateLimit = { Rate = 1e6, Burst = 1e6 }
		end
		local snapshot = TU3.DeepCopy(DS3.Get(victim))
		local targets = { victim, victim.UserId, tostring(victim.UserId), "Slot1", victimPerson, victimLife.Name, { victim.UserId }, { UserId = victim.UserId } }
		for name in pairs(Definitions.Functions) do
			for _, target in ipairs(targets) do
				invoke(server, name, attacker, target)
				invoke(server, name, attacker, target, target)
				invoke(server, name, attacker, "Slot1", target, true)
			end
		end
		for name, limit in pairs(saved) do
			Definitions.Functions[name].RateLimit = limit
		end
		local changes = diff(snapshot, DS3.Get(victim))
		eq(#changes, 0, "victim's data unchanged:\n  " .. table.concat(changes, "\n  "))
		server.close()
	end)

	-- ==================================================================
	section("Phase 10: remotes survive garbage")
	test("Every remote rejects garbage arguments cleanly (no server errors, no hangs)", function()
		local fuzzStore = MockDataStore.new()
		local server = boot("fuzz", fuzzStore)
		local Definitions = server.require("ReplicatedStorage.Shared.Net.RemoteDefinitions")
		local fuzzer = server.addPlayer(7301, "Fuzzer")
		local other = server.addPlayer(7302, "Other")
		task.wait(0.2)
		invoke(server, "StartNewLife", fuzzer, "Slot1", "Fuzz Life", false)
		local saved = {}
		for name, def in pairs(Definitions.Functions) do
			saved[name] = def.RateLimit
			def.RateLimit = { Rate = 1e6, Burst = 1e6 }
		end
		local big = {}
		for i = 1, 5000 do
			big[i] = i
		end
		local deep = {}
		local cursor = deep
		for _ = 1, 50 do
			cursor.Next = {}
			cursor = cursor.Next
		end
		local garbage = {
			true,
			0,
			-1,
			0.5,
			1e308,
			-1e308,
			0 / 0,
			math.huge,
			-math.huge,
			"",
			("x"):rep(200000),
			"\255\254\253",
			"Slot1",
			{},
			{ 1, 2, 3 },
			{ 1, x = 2 },
			{ [1] = 1, [3] = 3 },
			big,
			deep,
			other,
			H.Datatypes.Vector3.new(1, 2, 3),
		}
		local errors = {}
		local slow = {}
		local reasons = {}
		local calls = 0
		for name in pairs(Definitions.Functions) do
			local function try(...)
				local started = os.clock()
				local results = table.pack(pcall(invoke, server, name, fuzzer, ...))
				if not results[1] then
					table.insert(errors, name .. ": " .. tostring(results[2]))
				elseif results[2] == false and results[3] == "ServerError" then
					table.insert(errors, name .. " handler error")
				end
				calls += 1
				if results[1] and results[2] == false then
					reasons[tostring(results[3])] = (reasons[tostring(results[3])] or 0) + 1
				end
				if os.clock() - started > 1 then
					table.insert(slow, name)
				end
			end
			try()
			for _, g in ipairs(garbage) do
				try(g)
				try(g, g, g)
				try("Slot1", g, g)
			end
		end
		for name, limit in pairs(saved) do
			Definitions.Functions[name].RateLimit = limit
		end
		eq(#errors, 0, "errors:\n  " .. table.concat(errors, "\n  "))
		eq(#slow, 0, "slow remotes: " .. table.concat(slow, ", "))
		eq(reasons.RateLimited, nil, "every call reached its handler")
		ok(calls > 2500 and (reasons.BadArgs or 0) > 100, ("%d calls, %d rejected as bad arguments"):format(calls, reasons.BadArgs or 0))
		server.close()
		local good = TU.IsSerializable(fuzzStore:GetAsync("Player_7301"))
		ok(good, "the fuzzed player's data is still valid to save")
	end)
end
