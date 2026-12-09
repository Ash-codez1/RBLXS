--[[
	Run from the project root:   lune run tests/run.luau
	Executes the real src/ modules against the fake Roblox environment in harness.luau.
]]

local serde = require("@lune/serde")
local task = require("@lune/task")
local H = require("./harness")
local test, eq, ok, near, section = H.test, H.eq, H.ok, H.near, H.section

local unit = H.new({ Quiet = true })
local TableUtil = unit.require("ReplicatedStorage.Shared.Util.TableUtil")
local StatMath = unit.require("ReplicatedStorage.Shared.Util.StatMath")
local Signal = unit.require("ReplicatedStorage.Shared.Util.Signal")
local LifeStages = unit.require("ReplicatedStorage.Shared.Data.LifeStages")
local StatDefinitions = unit.require("ReplicatedStorage.Shared.Data.StatDefinitions")
local DataTemplate = unit.require("ReplicatedStorage.Shared.Data.DataTemplate")
local SessionLock = unit.require("ServerScriptService.Server.Lib.SessionLock")
local Validate = unit.require("ServerScriptService.Server.Lib.Validate")
local MockDataStore = unit.require("ServerScriptService.Server.Lib.MockDataStore")

-- ======================================================================
section("TableUtil")
test("DeepCopy produces independent nested tables", function()
	local a = { x = { y = { 1, 2 } } }
	local b = TableUtil.DeepCopy(a)
	b.x.y[1] = 99
	eq(a.x.y[1], 1)
end)
test("Reconcile fills missing keys without overwriting", function()
	local t = { a = 5, nested = { keep = true } }
	TableUtil.Reconcile(t, { a = 1, b = 2, nested = { keep = false, added = 3 }, list = {} })
	eq(t.a, 5)
	eq(t.b, 2)
	eq(t.nested.keep, true)
	eq(t.nested.added, 3)
	ok(type(t.list) == "table")
end)
test("Reconcile does not treat false as missing", function()
	local t = { slot = false }
	TableUtil.Reconcile(t, { slot = { Name = "x" } })
	eq(t.slot, false)
end)
test("TrimArray keeps the newest entries", function()
	local t = { 1, 2, 3, 4, 5 }
	TableUtil.TrimArray(t, 3)
	eq(#t, 3)
	eq(t[1], 3)
	eq(t[3], 5)
end)
test("IsSerializable rejects NaN, functions and mixed keys", function()
	ok(TableUtil.IsSerializable({ a = 1, b = { 1, 2 } }))
	ok(not TableUtil.IsSerializable({ a = 0 / 0 }))
	ok(not TableUtil.IsSerializable({ a = function() end }))
	ok(not TableUtil.IsSerializable({ [1] = "a", b = "c" }))
end)

test("Checkpoint / Rollback undo every change, back into the same tables", function()
	local list = { 1, 2 }
	local deep = { x = "y" }
	local root = { a = 1, list = list, nested = { deep = deep } }
	root.self = root -- cycles are fine
	local nested = root.nested
	local checkpoint = TableUtil.Checkpoint(root)
	root.a = 99
	root.b = "new"
	table.insert(list, 3)
	list[1] = 100
	deep.x = nil
	deep.z = true
	nested.added = { 5 }
	root.list = {}
	root.nested = nil
	TableUtil.Rollback(checkpoint)
	eq(root.a, 1)
	eq(root.b, nil)
	ok(root.list == list and root.nested == nested and nested.deep == deep and root.self == root, "the same table objects are back")
	eq(#list, 2)
	eq(list[1], 1)
	eq(deep.x, "y")
	eq(deep.z, nil)
	eq(nested.added, nil)
end)

-- ======================================================================
section("Signal")
test("Connect / Fire / Disconnect", function()
	local s = Signal.new()
	local total = 0
	local c = s:Connect(function(n)
		total += n
	end)
	s:Fire(2)
	c:Disconnect()
	s:Fire(5)
	eq(total, 2)
end)
test("Once fires only once", function()
	local s = Signal.new()
	local count = 0
	s:Once(function()
		count += 1
	end)
	s:Fire()
	s:Fire()
	eq(count, 1)
end)

-- ======================================================================
section("StatMath")
test("Apply clamps to [0, 100] and ignores unknown stats / NaN", function()
	local stats = { Happiness = 95, Health = 5 }
	local result, applied = StatMath.Apply(stats, { Happiness = 50, Health = -50, Hacked = 999, Wealth = 0 / 0 })
	eq(result.Happiness, 100)
	eq(result.Health, 0)
	eq(result.Hacked, nil)
	eq(result.Wealth, nil)
	eq(applied.Hacked, nil)
	eq(stats.Happiness, 95, "input not mutated")
end)
test("Diminishing returns near the top of the scale", function()
	local low = select(2, StatMath.Apply({ Intelligence = 20 }, { Intelligence = 10 }))
	local high = select(2, StatMath.Apply({ Intelligence = 85 }, { Intelligence = 10 }))
	ok(low.Intelligence > high.Intelligence, "gain at 20 should exceed gain at 85")
end)
test("Multipliers scale deltas", function()
	local _, base = StatMath.Apply({ Health = 50 }, { Health = -10 })
	local _, halved = StatMath.Apply({ Health = 50 }, { Health = -10 }, { Health = 0.5 })
	near(halved.Health, base.Health / 2, 0.11)
end)
test("WealthFromNetWorth log scale anchors", function()
	eq(StatMath.WealthFromNetWorth(0), 0)
	near(StatMath.WealthFromNetWorth(10000), 50, 0.1)
	near(StatMath.WealthFromNetWorth(1000000), 75, 0.1)
	eq(StatMath.WealthFromNetWorth(1e12), 100)
end)

section("Format / Traits")
local Format = unit.require("ReplicatedStorage.Shared.Util.Format")
local Traits = unit.require("ReplicatedStorage.Shared.Data.Traits")
test("Money and signed formatting", function()
	eq(Format.Money(0), "$0")
	eq(Format.Money(950), "$950")
	eq(Format.Money(12500), "$12,500")
	eq(Format.Money(1250000), "$1.25M")
	eq(Format.Money(-45), "-$45")
	eq(Format.Commas(1234567), "1,234,567")
	eq(Format.Signed(3), "+3")
	eq(Format.Signed(-1.25), "-1.3")
end)
test("Personalise inserts the name as plain text", function()
	eq(Format.Personalise("{name} grew up. Well done, {name}!", "Sam"), "Sam grew up. Well done, Sam!")
	eq(Format.Personalise("Hi {name}", "100%"), "Hi 100%", "a % in a name is just a character")
	eq(Format.Personalise("Hi {name}", "%1 %0 %%"), "Hi %1 %0 %%")
	eq(Format.Personalise("Hi {name}!", "{name}"), "Hi {name}!", "replaced once, not again")
	eq(Format.Personalise("No placeholder", "Sam"), "No placeholder")
end)
test("Trait gain multipliers stack and clamp", function()
	local m = Traits.GainMultipliers({ Studious = 2, Shy = 1 })
	near(m.Intelligence, 1 + 0.06 * 2 + 0.03, 0.001)
	near(m.Popularity, 0.95, 0.001)
	local capped = Traits.GainMultipliers({ Studious = 99 })
	ok(capped.Intelligence <= 1.5)
end)

-- ======================================================================
section("LifeStages / StatDefinitions")
test("Six stages with contiguous ages", function()
	eq(LifeStages.Count, 6)
	for i = 2, LifeStages.Count do
		eq(LifeStages.List[i].MinAge, LifeStages.List[i - 1].MaxAge + 1, "stage " .. i)
	end
end)
test("Final scenario of each stage lands on MaxAge", function()
	for _, stage in ipairs(LifeStages.List) do
		eq(LifeStages.AgeAfterScenario(stage.Id, stage.ScenariosPerStage), stage.MaxAge, stage.Key)
	end
end)
test("ForAge maps ages to stages", function()
	eq(LifeStages.ForAge(5).Key, "Childhood")
	eq(LifeStages.ForAge(30).Key, "Adult")
	eq(LifeStages.ForAge(200).Key, "Retirement")
end)
test("Eight stats with info", function()
	eq(#StatDefinitions.Order, 8)
	for _, name in ipairs(StatDefinitions.Order) do
		ok(StatDefinitions.Info[name], name)
	end
	ok(not StatDefinitions.IsValid("Money"))
end)

-- ======================================================================
section("DataTemplate")
test("NewProfile and NewLife are DataStore-serializable", function()
	local profile = DataTemplate.NewProfile()
	profile.Slots.Slot1 = DataTemplate.NewLife("Alex", 12345)
	local good, problem = TableUtil.IsSerializable(profile)
	ok(good, tostring(problem))
	eq(profile.Version, DataTemplate.CurrentVersion)
end)
test("Upgrade fills fields missing from an old save", function()
	local old = { Version = 1, Coins = 777, Slots = { Slot1 = { Name = "Old", Age = 30, Stats = { Happiness = 80 } } } }
	local upgraded = DataTemplate.Upgrade(old)
	ok(upgraded)
	eq(upgraded.Coins, 777)
	eq(upgraded.Slots.Slot2, false)
	eq(upgraded.Slots.Slot1.Age, 30)
	eq(upgraded.Slots.Slot1.Stats.Happiness, 80)
	eq(upgraded.Slots.Slot1.Stats.Health, 50, "missing stat filled")
	ok(upgraded.Settings.MusicVolume ~= nil)
end)
test("Upgrade refuses data from a newer schema", function()
	local result, reason = DataTemplate.Upgrade({ Version = DataTemplate.CurrentVersion + 1 })
	eq(result, nil)
	ok(reason and reason:find("newer"))
end)
test("Migrations run in order", function()
	local saved = DataTemplate.CurrentVersion
	DataTemplate.CurrentVersion = saved + 1
	DataTemplate.Migrations[saved] = function(profile)
		profile.Coins = (profile.Coins or 0) * 2
	end
	local upgraded = DataTemplate.Upgrade({ Version = saved, Coins = 10 })
	DataTemplate.CurrentVersion = saved
	DataTemplate.Migrations[saved] = nil
	eq(upgraded.Coins, 20)
	eq(upgraded.Version, saved + 1)
end)

-- ======================================================================
section("SessionLock")
test("Acquire on empty record", function()
	local rec, result = SessionLock.Acquire(nil, "A", 1000, 1800)
	eq(result, "Acquired")
	eq(rec.Lock.JobId, "A")
end)
test("Acquire blocked by another live server", function()
	local rec, result = SessionLock.Acquire({ Data = {}, Lock = { JobId = "B", Time = 1000 } }, "A", 1100, 1800)
	eq(rec, nil)
	eq(result, "Locked")
end)
test("Acquire takes over an expired lock", function()
	local _, result = SessionLock.Acquire({ Data = {}, Lock = { JobId = "B", Time = 0 } }, "A", 5000, 1800)
	eq(result, "Acquired")
end)
test("Write is cancelled if another server stole the lock", function()
	local rec, result = SessionLock.Write({ Data = {}, Lock = { JobId = "B", Time = 1 } }, "A", { Coins = 1 }, 2, false)
	eq(rec, nil)
	eq(result, "LockStolen")
end)
test("Write with release clears the lock", function()
	local rec = SessionLock.Write({ Data = {}, Lock = { JobId = "A", Time = 1 } }, "A", { Coins = 1 }, 2, true)
	eq(rec.Lock, nil)
	eq(rec.Data.Coins, 1)
end)

test("Every load is its own session, even on the same server", function()
	local rec = SessionLock.Acquire(nil, "A", 1000, 1800, "A/1")
	eq(rec.Lock.Session, "A/1")
	ok(SessionLock.Owns(rec, "A/1"))
	local blocked, result = SessionLock.Acquire(rec, "A", 1001, 1800, "A/2")
	eq(blocked, nil, "the next session on the same server waits for the first one's final save")
	eq(result, "Locked")
	eq((SessionLock.Write(rec, "A", { Coins = 1 }, 1002, false, "A/2")), nil, "and can't write")
	eq((SessionLock.Release({ Data = {}, Lock = { JobId = "B", Session = "B/1", Time = 1 } }, "A/1")), nil, "only the owner can give a lock back")
	local released = SessionLock.Release(rec, "A/1")
	eq(released.Lock, nil)
	eq(select(2, SessionLock.Acquire(released, "A", 1003, 1800, "A/2")), "Acquired")
end)
test("Newer saves are never locked; unreadable ones are kept aside", function()
	local rec, result = SessionLock.Acquire({ Data = { Version = 99 } }, "A", 1, 1800, "A/1", 3)
	eq(rec, nil, "nothing written")
	eq(result, "TooNew")
	local fixed, res2, info = SessionLock.Acquire("not a record", "A", 1, 1800, "A/1", 3)
	eq(res2, "Acquired")
	ok(info.Corrupt)
	eq(fixed.Corrupt.Value, "not a record", "a copy is kept")
	eq(fixed.Data, nil, "and the player starts fresh")
	local written = SessionLock.Write(fixed, "A", { Coins = 5 }, 2, true, "A/1")
	eq(written.Corrupt.Value, "not a record", "the copy survives later saves")
end)

-- ======================================================================
section("RequestGuard / TravelCheck / TradeLedger")
local RequestGuard = unit.require("ServerScriptService.Server.Lib.RequestGuard")
local TravelCheck = unit.require("ServerScriptService.Server.Lib.TravelCheck")
local TradeLedger = unit.require("ServerScriptService.Server.Lib.TradeLedger")
local V3 = H.Datatypes.Vector3
test("RequestGuard: every no doubles the wait (up to a limit); a yes wipes the slate", function()
	local now = 0
	local guard = RequestGuard.new(function()
		return now
	end)
	local a, b, c = { UserId = 1 }, { UserId = 2 }, { UserId = 3 }
	ok((guard:Check(a, b)), "the first request is fine")
	guard:Declined(a, b)
	local allowed, why, left = guard:Check(a, b)
	eq(allowed, false)
	eq(why, "TooSoon")
	eq(left, RequestGuard.Base)
	ok((guard:Check(a, c)), "asking someone else is fine")
	ok((guard:Check(b, a)), "and so is the other direction")
	now += RequestGuard.Base
	ok((guard:Check(a, b)), "allowed again once the wait is over")
	guard:Declined(a, b)
	eq(select(3, guard:Check(a, b)), RequestGuard.Base * 2, "twice as long after a second no")
	for _ = 1, 10 do
		guard:Declined(a, b)
	end
	eq(select(3, guard:Check(a, b)), RequestGuard.Max, "never longer than Max")
	guard:Accepted(a, b)
	ok((guard:Check(a, b)), "a yes resets it")
	guard:Declined(a, b)
	eq(select(3, guard:Check(a, b)), RequestGuard.Base, "back to the first wait")
	now += RequestGuard.Base + RequestGuard.Max + 1
	guard:Prune()
	eq(next(guard.Blocks), nil, "old entries are forgotten")
end)
test("TravelCheck: walking is fine, teleporting isn't, respawning starts afresh", function()
	local now = 0
	local travel = TravelCheck.new(function()
		return now
	end)
	local p = {}
	ok(travel:Allow(p, V3.new(0, 0, 0)), "the first spot is always fine")
	ok(travel:Allow(p, V3.new(TravelCheck.Grace - 1, 0, 0)), "right next to it")
	eq(travel:Allow(p, V3.new(1000, 0, 0)), false, "1000 studs away straight away")
	now += 10 -- 10 s of walking at 16 studs/s covers 160 studs
	ok(travel:Allow(p, V3.new(TravelCheck.Grace - 1 + 160, 0, 0)), "a walk")
	eq(travel:Allow(p, V3.new(5000, 0, 0)), false)
	eq(travel:Allow(p, V3.new(5000, 0, 0)), false, "refused tries don't move the last checked spot")
	travel:Reset(p)
	ok(travel:Allow(p, V3.new(5000, 0, 0)), "after respawning")
end)
test("TradeLedger: the first decision wins and is never changed", function()
	local record, decision = TradeLedger.Transform(nil, "Committed", 100)
	eq(decision, "Committed")
	eq(record.State, "Committed")
	eq(record.Time, 100)
	local fields = 0
	for _ in pairs(record) do
		fields += 1
	end
	eq(fields, 2, "nothing about the players is stored")
	local again, later = TradeLedger.Transform(record, "Cancelled", 200)
	eq(again, nil, "nothing is written over a decision")
	eq(later, "Committed")
	local cancelled = TradeLedger.Transform(nil, "Cancelled", 5)
	eq(select(2, TradeLedger.Transform(cancelled, "Committed", 6)), "Cancelled", "a late commit after a cancel stays cancelled")
	eq(select(2, TradeLedger.Transform({ State = "Odd" }, "Cancelled", 7)), "Cancelled", "junk is replaced")
end)
test("TradeLedger.Decide retries, and gives no answer if the DataStore never replies", function()
	local ledger = MockDataStore.new()
	ledger.RerunTransforms = true
	local calls = 0
	ledger.Fail = function(method)
		if method == "UpdateAsync" then
			calls += 1
			return if calls < 3 then "503: Service unavailable" else nil
		end
		return nil
	end
	eq(TradeLedger.Decide(ledger, "t1", "Committed", { Attempts = 4, RetryDelay = 0.01 }), "Committed")
	eq(calls, 3, "two failures, then it worked")
	ledger.Fail = function()
		return "503: Service unavailable"
	end
	eq(TradeLedger.Decide(ledger, "t2", "Committed", { Attempts = 2, RetryDelay = 0.01 }), nil)
	ledger.Fail = nil
	eq(ledger:GetAsync("Trade_t1").State, "Committed")
	eq(ledger:GetAsync("Trade_t2"), nil)
	eq(TradeLedger.Decide(ledger, "t1", "Cancelled"), "Committed", "asking again gives the same answer")
end)

-- ======================================================================
section("Validate")
test("Number/Integer/Id reject bad input", function()
	eq(Validate.Number(0 / 0, 0, 1), nil)
	eq(Validate.Number(2, 0, 1), nil)
	eq(Validate.Integer(1.5, 0, 5), nil)
	eq(Validate.Integer(3, 0, 5), 3)
	eq(Validate.Id("ok_id1"), "ok_id1")
	eq(Validate.Id("bad id!"), nil)
	eq(Validate.Id(string.rep("a", 100)), nil)
end)
test("Partial keeps only valid known keys", function()
	local schema = { Vol = { Kind = "Number", Min = 0, Max = 1 }, On = { Kind = "Boolean" }, Q = { Kind = "OneOf", Options = { "Low", "High" } } }
	local out = Validate.Partial({ Vol = 5, On = true, Q = "High", Evil = "x" }, schema)
	eq(out.Vol, nil)
	eq(out.On, true)
	eq(out.Q, "High")
	eq(out.Evil, nil)
	eq(next(Validate.Partial("not a table", schema)), nil)
end)

-- ======================================================================
-- Integration: boot the real server (Main.server.luau) with fake DataStores.
section("Server integration")

local sharedStore = MockDataStore.new()
local function makeDataStoreService()
	return {
		GetDataStore = function()
			return sharedStore
		end,
		GetRequestBudgetForRequestType = function()
			return 100
		end,
	}
end

local server = H.new({ JobId = "server-A", DataStoreService = makeDataStoreService(), Quiet = true })
server.run("ServerScriptService.Server.Main")
task.wait(0.05)
local DataService = server.require("ServerScriptService.Server.Services.DataService")
local StatService = server.require("ServerScriptService.Server.Services.StatService")
local NetS = server.require("ReplicatedStorage.Shared.Net")

test("Every server service loads (no silent failures)", function()
	local fs = require("@lune/fs")
	local expected = 0
	for _, name in ipairs(fs.readDir("src/server/Services")) do
		if name:match("%.luau$") then
			expected += 1
		end
	end
	for _, w in ipairs(server.warnings) do
		ok(not w:find("Failed to load") and not w:find("failed:"), "server warning: " .. w)
	end
	local loaded = 0
	for _, module in ipairs(server.game.ServerScriptService.Server.Services:GetChildren()) do
		local okReq = pcall(server.require, "ServerScriptService.Server.Services." .. module.Name)
		if okReq then
			loaded += 1
		end
	end
	eq(loaded, expected, "all services in src/server/Services load")
end)

test("Remotes folder created with every definition", function()
	for name in pairs(NetS.Definitions.Events) do
		ok(server.remote(name), name)
	end
	for name in pairs(NetS.Definitions.Functions) do
		ok(server.remote(name), name)
	end
	eq(DataService.UsingMockStore, false)
end)

local alice = server.addPlayer(101, "Alice")
task.wait(0.05)

test("New player gets a fresh profile", function()
	local data = DataService.Get(alice)
	ok(data, "loaded")
	eq(data.Coins, 100)
	eq(data.Slots.Slot1, false)
end)

test("GetData remote returns a sanitized snapshot", function()
	DataService.Update(alice, function(data)
		data.Slots.Slot1 = DataTemplate.NewLife("Alice", 4242)
		table.insert(data.ProcessedReceipts, "r1")
	end)
	local okResult, snapshot = server.remote("GetData").OnServerInvoke(alice)
	eq(okResult, true)
	eq(snapshot.Slots.Slot1.Seed, nil, "seed hidden")
	eq(snapshot.ProcessedReceipts, nil, "receipts hidden")
	eq(DataService.Get(alice).Slots.Slot1.Seed, 4242, "server keeps seed")
end)

test("Data changes replicate to the owning client only (throttled), as patches", function()
	-- The first push (or a GetData answer) is the whole profile; after that only changes.
	local snapshots, patches = server.remote("DataSnapshot"), server.remote("DataPatch")
	server.remote("GetData").OnServerInvoke(alice)
	table.clear(snapshots.Fired)
	table.clear(patches.Fired)
	for _ = 1, 5 do
		DataService.Update(alice, function(data)
			data.Coins += 1
		end)
	end
	task.wait(0.25)
	eq(#snapshots.Fired, 0, "no full copies")
	eq(#patches.Fired, 1, "5 updates coalesced into 1 push")
	eq(patches.Fired[1].Player, alice)
	local patch = patches.Fired[1].Args[1]
	eq(#patch.Ops, 1, "only the coins changed")
	eq(table.concat(patch.Ops[1].P, "."), "Coins")
	eq(patch.Ops[1].V, 105)
end)

test("Patches carry only what changed, in order", function()
	local patches = server.remote("DataPatch")
	local _, _, seq = server.remote("GetData").OnServerInvoke(alice)
	ok(type(seq) == "number", "a full copy says which patch comes next")
	table.clear(patches.Fired)
	DataService.Update(alice, function()
		-- no change: nothing to send
	end)
	task.wait(0.25)
	eq(#patches.Fired, 0, "an update that changes nothing sends nothing")
	DataService.Update(alice, function(data)
		table.insert(data.LifeHistory, { Id = 1, Name = "Test" })
	end)
	task.wait(0.25)
	local patch = patches.Fired[#patches.Fired].Args[1]
	eq(patch.Seq, seq + 1, "numbered after the full copy")
	eq(#patch.Ops, 1)
	eq(table.concat(patch.Ops[1].P, "."), "LifeHistory.1", "just the new entry")
	eq(patch.Ops[1].V.Name, "Test")
	DataService.Update(alice, function(data)
		table.clear(data.LifeHistory)
		data.Slots.Slot1.Seed = 999
		data.ProcessedReceipts = { "secret" }
	end)
	task.wait(0.25)
	patch = patches.Fired[#patches.Fired].Args[1]
	eq(patch.Seq, seq + 2)
	local json = serde.encode("json", patch)
	ok(not json:find("Seed", 1, true) and not json:find("secret", 1, true), "server-only fields never sent: " .. json)
end)

test("StatService.Apply changes the active life and fires StatsChanged", function()
	local fired = nil
	StatService.StatsChanged:Once(function(_, applied, reason)
		fired = reason
	end)
	local applied = StatService.Apply(alice, { Intelligence = 10, Happiness = -5 }, "Studied")
	ok(applied and applied.Intelligence > 0)
	ok(StatService.Get(alice).Intelligence > 50)
	eq(fired, "Studied")
end)

test("UpdateSettings validates and drops bad values", function()
	local invoke = server.remote("UpdateSettings").OnServerInvoke
	local success, clean = invoke(alice, { MusicVolume = 0.2, UIScale = 99, Graphics = "Ultra", Hack = true })
	eq(success, true)
	eq(clean.MusicVolume, 0.2)
	eq(clean.UIScale, nil)
	local data = DataService.Get(alice)
	eq(data.Settings.MusicVolume, 0.2)
	eq(data.Settings.UIScale, 1)
	eq(data.Settings.Graphics, "Auto")
	eq(data.Hack, nil)
	local fail, reason = invoke(alice, "garbage")
	eq(fail, false)
	eq(reason, "NothingValid")
end)

test("Remote rate limiting rejects spam", function()
	local invoke = server.remote("UpdatePrivacy").OnServerInvoke
	local rejected = 0
	for _ = 1, 10 do
		local success, reason = invoke(alice, { ShareStats = "Nobody" })
		if not success and reason == "RateLimited" then
			rejected += 1
		end
	end
	ok(rejected >= 5, "expected >=5 rejections, got " .. rejected)
	eq(DataService.Get(alice).Privacy.ShareStats, "Nobody")
end)

test("Handler errors are caught and reported as ServerError", function()
	local h = H.new({ Quiet = true })
	local Net = h.require("ReplicatedStorage.Shared.Net")
	Net.Definitions.Functions.__TestBoom = {}
	Net.Init()
	Net.Handle("__TestBoom", function()
		error("kaboom")
	end)
	local fakePlayer = { Name = "Tester" }
	local success, reason = h.remote("__TestBoom").OnServerInvoke(fakePlayer)
	Net.Definitions.Functions.__TestBoom = nil
	eq(success, false)
	eq(reason, "ServerError")
end)

test("A second server cannot load a player whose data is locked", function()
	-- Flush Alice's data under server A's lock first.
	ok(DataService.SaveNow(alice), "save")
	local record = sharedStore:GetAsync("Player_101")
	eq(record.Lock.JobId, "server-A")
	local _, status = SessionLock.Acquire(record, "server-B", os.time(), 1800)
	eq(status, "Locked")
end)

test("Leaving saves and releases the lock; rejoining restores data", function()
	server.removePlayer(alice)
	task.wait(0.05)
	eq(DataService.IsLoaded(alice), false)
	local record = sharedStore:GetAsync("Player_101")
	eq(record.Lock, nil, "lock released")
	eq(record.Data.Coins, 105)
	ok(record.Data.Slots.Slot1.Stats.Intelligence > 50)

	-- Rejoin on a different server.
	local serverB = H.new({ JobId = "server-B", DataStoreService = makeDataStoreService(), Quiet = true })
	serverB.run("ServerScriptService.Server.Main")
	local aliceAgain = serverB.addPlayer(101, "Alice")
	task.wait(0.05)
	local DataServiceB = serverB.require("ServerScriptService.Server.Services.DataService")
	local data = DataServiceB.Get(aliceAgain)
	ok(data, "loaded on server B")
	eq(data.Coins, 105)
	eq(data.Slots.Slot1.Name, "Alice")
	eq(sharedStore:GetAsync("Player_101").Lock.JobId, "server-B")
	serverB.close()
	eq(sharedStore:GetAsync("Player_101").Lock, nil, "BindToClose released the lock")
end)

test("Two players' data stays separate", function()
	local p1 = server.addPlayer(201, "P1")
	local p2 = server.addPlayer(202, "P2")
	task.wait(0.05)
	DataService.Update(p1, function(d)
		d.Slots.Slot1 = DataTemplate.NewLife("P1", 1)
	end)
	DataService.Update(p2, function(d)
		d.Slots.Slot1 = DataTemplate.NewLife("P2", 2)
	end)
	StatService.Apply(p1, { Wealth = 40 }, "test")
	eq(StatService.Get(p2).Wealth, 0, "p2 unaffected")
	ok(StatService.Get(p1).Wealth > 0)
	server.close()
	ok(sharedStore:GetAsync("Player_201").Data.Slots.Slot1.Stats.Wealth > 0)
	eq(sharedStore:GetAsync("Player_202").Data.Slots.Slot1.Stats.Wealth, 0)
end)

test("Falls back to MockDataStore when DataStores are unavailable (Studio)", function()
	local studio = H.new({ IsStudio = true, Quiet = true })
	studio.run("ServerScriptService.Server.Main")
	local ds = studio.require("ServerScriptService.Server.Services.DataService")
	eq(ds.UsingMockStore, true)
	local p = studio.addPlayer(301, "StudioTester")
	task.wait(0.05)
	ok(ds.Get(p), "loaded from mock")
	studio.close()
end)

for _, name in ipairs({ "life_spec", "multiplayer_spec", "shop_spec", "world_spec", "extras_spec", "save_spec", "security_spec", "client_spec", "mobile_spec", "fixes_spec", "audio_spec", "perf_spec", "graphics_spec", "leak_spec", "stress_spec", "monkey_spec", "session_spec", "anim_spec" }) do
	H.runSpec(name, require("./" .. name))
end

-- ======================================================================
H.finish()
