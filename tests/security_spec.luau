--[[
	Phase 10 security tests: text players type, Life Circles that can't be
	gamed, request spam and the "Requests" privacy setting, city events,
	leaderboard reads, and trades that never half-happen (crash windows),
	then data erasure. Called from tests/run.luau.
]]

local task = require("@lune/task")

return function(H)
	local test, eq, ok, section, cleanup = H.test, H.eq, H.ok, H.section, H.cleanup
	local probe = H.new({ Quiet = true })
	local MockDataStore = probe.require("ServerScriptService.Server.Lib.MockDataStore")
	local MockOrderedDataStore = probe.require("ServerScriptService.Server.Lib.MockOrderedDataStore")
	local ProbeConfig = probe.require("ReplicatedStorage.Shared.Config")

	-- Counts calls to leaderboard stores (writes and top-list reads) in `calls`.
	local function countingOrdered(calls)
		local real = MockOrderedDataStore.new()
		return setmetatable({ Real = real }, {
			__index = function(_, key)
				local value = real[key]
				if type(value) ~= "function" then
					return value
				end
				return function(_, ...)
					calls[key] = (calls[key] or 0) + 1
					return value(real, ...)
				end
			end,
		})
	end

	-- One set of DataStores (by name) that several servers can share.
	-- (Servers from earlier tests keep running their timers, so nothing is shared between sets.)
	local function newStores()
		local stores = { Named = {}, Ordered = {}, BoardCalls = { SetAsync = 0, RemoveAsync = 0, GetSortedAsync = 0, GetAsync = 0 } }
		for _, name in ipairs({ ProbeConfig.DataStoreName, ProbeConfig.TradeStoreName }) do
			stores.Named[name] = MockDataStore.new()
			stores.Named[name].RerunTransforms = true -- every transform must give the same answer twice
		end
		stores.Service = {
			GetDataStore = function(_, name)
				stores.Named[name] = stores.Named[name] or MockDataStore.new()
				return stores.Named[name]
			end,
			GetOrderedDataStore = function(_, name)
				stores.Ordered[name] = stores.Ordered[name] or countingOrdered(stores.BoardCalls)
				return stores.Ordered[name]
			end,
			GetRequestBudgetForRequestType = function()
				return 100
			end,
		}
		return stores
	end

	local function boot(jobId: string, stores, configure: ((any) -> ())?)
		local server = H.new({ Quiet = true, JobId = jobId, DataStoreService = stores.Service })
		if configure then
			configure(server.require("ReplicatedStorage.Shared.Config"))
		end
		server.run("ServerScriptService.Server.Main")
		task.wait(0.05)
		return server
	end

	local function invoke(server, name, player, ...)
		return server.remote(name).OnServerInvoke(player, ...)
	end

	local function fired(server, remoteName, target)
		local list = {}
		for _, f in ipairs(server.remote(remoteName).Fired) do
			if f.Player == target then
				table.insert(list, f.Args[1])
			end
		end
		return list
	end
	local function last(server, remoteName, target)
		local list = fired(server, remoteName, target)
		return list[#list]
	end

	-- True if `text` appears anywhere in `value` (keys and strings, nested).
	local function mentions(value, text, seen)
		if type(value) == "string" then
			return value:find(text, 1, true) ~= nil
		elseif type(value) ~= "table" then
			return false
		end
		seen = seen or {}
		if seen[value] then
			return false
		end
		seen[value] = true
		for k, v in pairs(value) do
			if mentions(k, text, seen) or mentions(v, text, seen) then
				return true
			end
		end
		return false
	end

	-- Paths where two values differ.
	local function diff(a, b, path, out)
		out = out or {}
		path = path or "root"
		if type(a) ~= "table" or type(b) ~= "table" then
			if a ~= b then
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

	-- A loaded player with an adult (or child) life in Slot1.
	local function withLife(server, id, name, age, money)
		local DS = server.require("ServerScriptService.Server.Services.DataService")
		local DT = server.require("ReplicatedStorage.Shared.Data.DataTemplate")
		local p = server.addPlayer(id, name)
		local deadline = os.clock() + 5
		while not DS.Get(p) and os.clock() < deadline do
			task.wait(0.02)
		end
		DS.Update(p, function(d)
			local life = DT.NewLife(name .. "Life", id * 7)
			life.Age = age
			life.Stage = if age >= 26 then 4 elseif age >= 19 then 3 elseif age >= 13 then 2 else 1
			life.Money = money or 0
			d.Slots.Slot1 = life
			d.ActiveSlot = "Slot1"
		end)
		return p
	end

	-- ==================================================================
	section("Phase 10: text players type")
	do
		local stores = newStores()
		local server = boot("text", stores)
		local LS = server.require("ServerScriptService.Server.Services.LifeService")
		local Definitions = server.require("ReplicatedStorage.Shared.Net.RemoteDefinitions")
		local startLimit = Definitions.Functions.StartNewLife.RateLimit
		Definitions.Functions.StartNewLife.RateLimit = { Rate = 1e6, Burst = 1e6 } -- several starts in a row
		local p = server.addPlayer(8001, "Percent")
		task.wait(0.15)

		test("Names with < or > are refused (they could add rich-text tags on other screens)", function()
			for _, bad in ipairs({ "<b>Bold</b>", "Sam<", "a>b", '<font color="#f00">x</font>' }) do
				eq(select(2, invoke(server, "StartNewLife", p, "Slot1", bad, false)), "BadName", bad)
			end
		end)

		test("A name with % plays a whole life; it appears exactly as typed", function()
			local name = "100% Sam %1"
			ok((invoke(server, "StartNewLife", p, "Slot1", name, false)), "started")
			local seen, final = false, nil
			for _ = 1, 150 do
				local okS, scenario = LS.GetScenario(p)
				if not okS then
					break
				end
				seen = seen or mentions(scenario, name)
				local pick = nil
				for _, choice in ipairs(scenario.Choices) do
					if not choice.Locked then
						pick = choice
						break
					end
				end
				local okC, outcome = LS.MakeChoice(p, scenario.Id, pick.Id)
				ok(okC, "choice made: " .. tostring(outcome))
				if not okC then
					break
				end
				seen = seen or mentions(outcome, name)
				if outcome.LifeCompleted then
					final = outcome
					break
				end
			end
			ok(final, "the life reached its end")
			ok(seen, "the name shows up in the story")
			ok(final and type(final.Final.Ending.Line) == "string", "the final reveal is written")
			eq(#server.errors, 0, table.concat(server.errors, "\n"))
		end)
		Definitions.Functions.StartNewLife.RateLimit = startLimit
		server.close()
	end

	-- ==================================================================
	section("Phase 10: Life Circles can't be gamed")
	do
		local stores = newStores()
		local server = boot("circles", stores)
		local Party = server.require("ServerScriptService.Server.Services.PartyService")
		local Trade = server.require("ServerScriptService.Server.Services.TradeService")
		local City = server.require("ServerScriptService.Server.Services.CityEventService")
		local DS = server.require("ServerScriptService.Server.Services.DataService")
		local DT = server.require("ReplicatedStorage.Shared.Data.DataTemplate")
		local TU = server.require("ReplicatedStorage.Shared.Util.TableUtil")
		local Config = server.require("ReplicatedStorage.Shared.Config")
		local ana = withLife(server, 8101, "Ana", 30, 50000)
		local ben = withLife(server, 8102, "Ben", 27, 30000)
		local cara = withLife(server, 8103, "Cara", 35, 20000)
		local dan = withLife(server, 8104, "Dan", 33, 20000)
		local eve = withLife(server, 8105, "Eve", 29, 20000)
		local everyone = { ana, ben, cara, dan, eve }
		local function life(p)
			return DS.GetActiveLife(p)
		end
		local function leaveAll()
			for _, p in ipairs(everyone) do
				Party.Leave(p)
			end
		end
		local function form(leader, ...)
			for _, member in ipairs({ ... }) do
				local okI, res = Party.Invite(leader, member.UserId)
				assert(okI, "invite " .. member.Name .. ": " .. tostring(res))
				assert(Party.Respond(member, res.InviteId, true))
			end
		end
		-- Starts a group event and returns its id and a choice anyone can vote for.
		local function startEvent(starter)
			Party._clearCooldowns()
			local okE, ev = Party.StartEvent(starter, "G_DayOut")
			assert(okE, "event: " .. tostring(ev))
			local choice = nil
			for _, c in ipairs(last(server, "GroupEvent", starter).Choices) do
				if not c.Locked then
					choice = c.Id
					break
				end
			end
			return ev.EventId, choice
		end
		local function resultsFor(p, eventId)
			local list = {}
			for _, r in ipairs(fired(server, "GroupEventResult", p)) do
				if r.EventId == eventId then
					table.insert(list, r)
				end
			end
			return list
		end

		test("The group-event cooldown is each player's own: re-forming the circle doesn't skip it", function()
			form(ana, ben)
			local eventId, choice = startEvent(ana)
			ok((Party.Vote(ana, eventId, choice)))
			ok((Party.Vote(ben, eventId, choice)))
			task.wait(0.05)
			eq(#resultsFor(ana, eventId), 1, "resolved")
			ok(DS.Get(ana).Cooldowns.GroupEvent > 0, "kept in Ana's save")
			eq(select(2, Party.StartEvent(ana)), "Cooldown")
			Party.Leave(ana) -- a circle of one dissolves
			eq(Party.PartyOf(ben), nil)
			form(ana, ben)
			eq(select(2, Party.StartEvent(ben)), "Cooldown", "a new circle with the same people")
			leaveAll()
			form(cara, ana)
			eq(select(2, Party.StartEvent(cara)), "Cooldown", "joining someone else's circle")
			ok(last(server, "PartyUpdate", cara).EventCooldown > 0, "the circle shows the wait")
			leaveAll()
		end)

		test("Someone who joins during a vote can't vote and isn't affected by it", function()
			form(ana, ben)
			local eventId, choice = startEvent(ana)
			form(ana, dan)
			ok(Party.SameParty(ana, dan), "Dan joined mid-vote")
			task.wait(0.5) -- let achievement checks for joining a circle settle
			local before = TU.DeepCopy(DS.Get(dan))
			eq(select(2, Party.Vote(dan, eventId, choice)), "NotInEvent")
			ok((Party.Vote(ana, eventId, choice)))
			ok((Party.Vote(ben, eventId, choice)))
			task.wait(0.05)
			eq(Party.PartyOf(ana).Event, nil, "resolved without waiting for Dan")
			eq(#resultsFor(ana, eventId), 1)
			eq(#resultsFor(dan, eventId), 0, "no result for Dan")
			local changes = diff(before, DS.Get(dan))
			eq(#changes, 0, "Dan's data unchanged:\n  " .. table.concat(changes, "\n  "))
			for _, note in ipairs(fired(server, "Notify", dan)) do
				ok(not (type(note.Text) == "string" and note.Text:find("during the vote", 1, true)), "no note about a vote Dan wasn't part of")
			end
			for _, voter in ipairs({ ana, ben }) do
				for _, person in ipairs(life(voter).People) do
					ok(person.PlayerUserId ~= dan.UserId, voter.Name .. "'s life didn't gain Dan from a vote Dan wasn't in")
				end
			end
			leaveAll()
		end)

		test("A voter who switches to another life during the vote is left out", function()
			form(ana, ben)
			local eventId, choice = startEvent(ana)
			DS.Update(ben, function(d)
				local other = DT.NewLife("Ben Other", 99)
				other.Age, other.Stage = 27, 4
				d.Slots.Slot2 = other
				d.ActiveSlot = "Slot2"
			end)
			local voted = TU.DeepCopy(DS.Get(ben).Slots.Slot1)
			local switched = TU.DeepCopy(DS.Get(ben).Slots.Slot2)
			ok((Party.Vote(ana, eventId, choice)))
			ok((Party.Vote(ben, eventId, choice)))
			task.wait(0.05)
			eq(#resultsFor(ana, eventId), 1, "Ana's life got the result")
			eq(#resultsFor(ben, eventId), 0, "Ben's didn't")
			eq(#diff(voted, DS.Get(ben).Slots.Slot1), 0, "the life Ben voted with is unchanged")
			eq(#diff(switched, DS.Get(ben).Slots.Slot2), 0, "and so is the one Ben switched to")
			local told = false
			for _, note in ipairs(fired(server, "Notify", ben)) do
				told = told or (type(note.Text) == "string" and note.Text:find("life changed during the vote", 1, true) ~= nil)
			end
			ok(told, "Ben is told why")
			DS.Update(ben, function(d)
				d.ActiveSlot = "Slot1"
			end)
			leaveAll()
		end)

		test("Circle members only see each other's life if \"My life stats\" allows it", function()
			DS.Update(dan, function(d)
				d.Privacy.ShareStats = "Nobody"
			end)
			form(cara, dan)
			local _, state = invoke(server, "GetPartyState", cara)
			local danInfo, caraInfo = nil, nil
			for _, m in ipairs(state.Members) do
				if m.UserId == dan.UserId then
					danInfo = m
				elseif m.UserId == cara.UserId then
					caraInfo = m
				end
			end
			eq(danInfo.Private, true, "Dan's life is private")
			eq(danInfo.LifeName, nil)
			eq(danInfo.Age, nil)
			eq(caraInfo.LifeName, "CaraLife", "Cara's isn't")
			local _, own = invoke(server, "GetPartyState", dan)
			for _, m in ipairs(own.Members) do
				if m.UserId == dan.UserId then
					eq(m.LifeName, "DanLife", "Dan still sees their own")
				end
			end
			local eventId, choice = startEvent(cara)
			Party.Vote(cara, eventId, choice)
			Party.Vote(dan, eventId, choice)
			task.wait(0.05)
			local inCara = nil
			for _, person in ipairs(life(cara).People) do
				if person.PlayerUserId == dan.UserId then
					inCara = person
				end
			end
			ok(inCara and inCara.Name == "Dan", "Dan appears in Cara's life by display name: " .. tostring(inCara and inCara.Name))
			local inDan = nil
			for _, person in ipairs(life(dan).People) do
				if person.PlayerUserId == cara.UserId then
					inDan = person
				end
			end
			ok(inDan and inDan.Name == "CaraLife", "Cara shares, so Cara's life name is used")
			for _, remoteName in ipairs({ "PartyUpdate", "GroupEvent", "GroupVote", "GroupEventResult", "Notify" }) do
				for _, payload in ipairs(fired(server, remoteName, cara)) do
					ok(not mentions(payload, "DanLife"), remoteName .. " never tells Cara Dan's life")
				end
			end
			DS.Update(dan, function(d)
				d.Privacy.ShareStats = "Friends"
			end)
			leaveAll()
		end)

		-- ==============================================================
		section("Phase 10: request spam and the Requests setting")
		test("Invites: every no makes the same player wait longer; ignoring one counts as a no", function()
			local guard = Party._inviteGuard
			local fake = 1000
			local inviteSeconds = Party.InviteSeconds
			guard.Clock = function()
				return fake
			end
			cleanup(function()
				guard.Clock = os.clock
				table.clear(guard.Blocks)
				Party.InviteSeconds = inviteSeconds
				leaveAll()
			end)
			local _, inv = Party.Invite(ana, eve.UserId)
			ok((Party.Respond(eve, inv.InviteId, false)), "Eve says no")
			local allowed, why, seconds = Party.Invite(ana, eve.UserId)
			eq(allowed, false)
			eq(why, "TooSoon")
			eq(seconds, 20)
			local okBen, benInvite = Party.Invite(ben, eve.UserId)
			ok(okBen, "other players can still invite Eve")
			Party.Respond(eve, benInvite.InviteId, false)
			fake += 20
			local okAgain, inv2 = Party.Invite(ana, eve.UserId)
			ok(okAgain, "allowed once the wait is over")
			Party.Respond(eve, inv2.InviteId, false)
			eq(select(3, Party.Invite(ana, eve.UserId)), 40, "twice as long after a second no")
			fake += 40
			Party.InviteSeconds = 0.05
			ok((Party.Invite(ana, eve.UserId)), "a third invite")
			task.wait(0.1)
			Party.InviteSeconds = inviteSeconds
			eq(select(2, Party.Invite(ana, eve.UserId)), "TooSoon", "Eve ignored it: that counts as a no")
			eq(select(3, Party.Invite(ana, eve.UserId)), 80)
		end)

		test("A player can only have a few invites waiting at once", function()
			leaveAll()
			Party.InviteSeconds = 45
			for _, from in ipairs({ ana, ben, cara }) do
				ok((Party.Invite(from, eve.UserId)), from.Name .. " invites Eve")
			end
			eq(select(2, Party.Invite(dan, eve.UserId)), "TheyHaveInvites", "the fourth waits")
			eq(Party.MaxPendingInvites, 3)
		end)

		test("Requests: Nobody blocks invites and trade requests; Friends allows circle members only", function()
			local cooldown = Trade.RequestCooldown
			Trade.RequestCooldown = 0
			cleanup(function()
				Trade.RequestCooldown = cooldown
				DS.Update(eve, function(d)
					d.Privacy.Requests = "Everyone"
				end)
				leaveAll()
			end)
			ok((invoke(server, "UpdatePrivacy", eve, { Requests = "Nobody" })), "Eve chooses Nobody")
			eq(DS.Get(eve).Privacy.Requests, "Nobody")
			eq(select(2, Party.Invite(dan, eve.UserId)), "NotAccepting")
			eq(select(2, Trade.Request(dan, eve.UserId)), "NotAccepting")
			eq(select(2, invoke(server, "UpdatePrivacy", eve, { Requests = "Bogus" })), "NothingValid", "a bad value is refused")
			eq(DS.Get(eve).Privacy.Requests, "Nobody")
			-- Eve accepts an invite that was already waiting, so Ana and Eve share a circle.
			local waiting = nil
			for _, inv in ipairs(fired(server, "PartyInviteReceived", eve)) do
				if inv.FromUserId == ana.UserId then
					waiting = inv
				end
			end
			ok((Party.Respond(eve, waiting.InviteId, true)), "Eve joins Ana's circle")
			ok((invoke(server, "UpdatePrivacy", eve, { Requests = "Friends" })))
			eq(select(2, Trade.Request(dan, eve.UserId)), "NotAccepting", "strangers still can't")
			local okTrade, requestId = Trade.Request(ana, eve.UserId)
			ok(okTrade, "circle members count as friends: " .. tostring(requestId))
			Trade.Respond(eve, requestId, false)
			ok((invoke(server, "UpdatePrivacy", eve, { Requests = "Everyone" })))
		end)

		test("Trade requests: the same growing wait after a no, and a cap on waiting requests", function()
			local guard = Trade._requestGuard
			table.clear(guard.Blocks)
			local fake = 5000
			local cooldown = Trade.RequestCooldown
			Trade.RequestCooldown = 0
			guard.Clock = function()
				return fake
			end
			cleanup(function()
				guard.Clock = os.clock
				table.clear(guard.Blocks)
				Trade.RequestCooldown = cooldown
			end)
			local _, first = Trade.Request(cara, dan.UserId)
			Trade.Respond(dan, first, false)
			eq(select(2, Trade.Request(cara, dan.UserId)), "TooSoon")
			fake += 20
			local okAgain, second = Trade.Request(cara, dan.UserId)
			ok(okAgain, "allowed after the wait")
			Trade.Respond(dan, second, false)
			eq(select(3, Trade.Request(cara, dan.UserId)), 40)
			guard.Clock = os.clock
			table.clear(guard.Blocks)
			for _, from in ipairs({ ana, ben, cara }) do
				ok((Trade.Request(from, eve.UserId)), from.Name .. " asks Eve")
			end
			eq(select(2, Trade.Request(dan, eve.UserId)), "TheyHaveRequests")
		end)

		-- ==============================================================
		section("Phase 10: city events check the life they change")
		test("Switching to a younger life after the invite doesn't get round an event's age limit", function()
			local joinSeconds = Config.CityEventJoinSeconds
			Config.CityEventJoinSeconds = 0.6
			cleanup(function()
				Config.CityEventJoinSeconds = joinSeconds
				DS.Update(ana, function(d)
					d.ActiveSlot = "Slot1"
				end)
			end)
			local okT, res = City.Trigger("CE_Market")
			ok(okT, "triggered")
			eq(last(server, "CityEvent", ana).Eligible, true, "Ana's adult life was invited")
			local kidSlot = DT.SlotIds[#DT.SlotIds]
			DS.Update(ana, function(d)
				local kid = DT.NewLife("Kid Ana", 5)
				kid.Age, kid.Stage = 10, 1
				d.Slots[kidSlot] = kid
				d.ActiveSlot = kidSlot
			end)
			local kid = TU.DeepCopy(DS.Get(ana).Slots[kidSlot])
			eq(select(2, City.Respond(ana, res.EventId, true)), "NotEligible")
			eq(#diff(kid, DS.Get(ana).Slots[kidSlot]), 0, "the child's life is unchanged")
			DS.Update(ana, function(d)
				d.ActiveSlot = "Slot1"
			end)
			ok((City.Respond(ana, res.EventId, true)), "back on the invited life, joining works")
			task.wait(0.7)
		end)

		test("No errors on the server", function()
			eq(#server.errors, 0, table.concat(server.errors, "\n"))
		end)
		server.close()
	end

	-- ==================================================================
	section("Phase 10: leaderboards")
	do
		local stores = newStores()
		local server = boot("boards", stores)
		local DS = server.require("ServerScriptService.Server.Services.DataService")
		local Boards = server.require("ServerScriptService.Server.Services.LeaderboardService")
		local Leaderboards = server.require("ReplicatedStorage.Shared.Data.Leaderboards")
		local boardCalls = stores.BoardCalls
		local ranker = withLife(server, 8201, "Ranker", 30)
		local rival = withLife(server, 8202, "Rival", 30)
		task.wait(0.1)

		-- BestStreak: a board the Plaza's Hall of Fame doesn't read, so nothing else has cached it.
		local BOARD = "BestStreak"
		local function setStreak(p, n)
			DS.Update(p, function(d)
				d.Daily.BestStreak = n
			end)
		end
		test("Opening a board never writes; repeated opens are served from the cache", function()
			setStreak(rival, 9)
			Boards.Submit(rival) -- as the regular submit loop would
			setStreak(ranker, 4)
			local writes, reads = boardCalls.SetAsync + boardCalls.RemoveAsync, boardCalls.GetSortedAsync
			local results = {}
			for i = 1, 4 do
				local okB, board = invoke(server, "GetLeaderboard", ranker, BOARD, "Global")
				ok(okB, "opened " .. i)
				results[i] = board
			end
			eq(boardCalls.SetAsync + boardCalls.RemoveAsync, writes, "no writes from opening boards")
			eq(boardCalls.GetSortedAsync, reads + 1, "one read for four opens")
			local you = results[4].You
			ok(you and you.Value == 4 and you.Rank == 2, "your own row is live, even before it's submitted")
			eq(results[4].Entries[1].UserId, rival.UserId)
			eq(results[4].Entries[1].Value, 9)
			setStreak(rival, 12)
			Boards.Submit(rival)
			ok(boardCalls.SetAsync > writes, "the submit loop wrote the new score")
			local again = Boards.GlobalFor(ranker, BOARD)
			eq(boardCalls.GetSortedAsync, reads + 1, "and didn't throw away the cached top list")
			eq(again[1].Value, 9, "others' rows update when the cache does")
		end)

		test("Hiding your stats removes you from global boards (and says so)", function()
			local store = stores.Ordered[Leaderboards.StorePrefix .. BOARD]
			Boards.Submit(ranker)
			eq(store.Real:GetAsync(tostring(ranker.UserId)), 4, "submitted while shared")
			DS.Update(ranker, function(d)
				d.Privacy.ShareStats = "Nobody"
			end)
			for _, entry in ipairs(Boards.GlobalFor(ranker, BOARD)) do
				ok(entry.UserId ~= ranker.UserId, "not listed")
			end
			task.wait(2.1) -- the remote allows one more open every 2 seconds
			local _, board = invoke(server, "GetLeaderboard", ranker, BOARD, "Global")
			eq(board.Hidden, true)
			eq(board.You, nil)
			Boards.Submit(ranker)
			eq(store.Real:GetAsync(tostring(ranker.UserId)), nil, "removed from the board")
			for _, entry in ipairs(Boards.GlobalFor(rival, BOARD)) do
				ok(entry.UserId ~= ranker.UserId, "others don't see them either")
			end
		end)
		server.close()
	end

	-- ==================================================================
	section("Phase 10: trades never half-happen")
	do
		local stores = newStores()
		local profiles = stores.Named[ProbeConfig.DataStoreName]
		local ledger = stores.Named[ProbeConfig.TradeStoreName]
		local server = boot("trades-1", stores)
		local DS = server.require("ServerScriptService.Server.Services.DataService")
		local Trade = server.require("ServerScriptService.Server.Services.TradeService")
		local Catalog = server.require("ReplicatedStorage.Shared.Data.Catalog")
		local TradeLedger = server.require("ServerScriptService.Server.Lib.TradeLedger")
		local Config = server.require("ReplicatedStorage.Shared.Config")
		Trade.RequestCooldown = 0
		Trade.LedgerRetryDelay = 0.05

		local tradable, used = {}, 0
		for _, item in ipairs(Catalog.Items) do
			if Catalog.IsTradable(item) then
				table.insert(tradable, item.Id)
			end
		end
		-- A different item every time.
		local function freshItem(p)
			used += 1
			local id = tradable[used]
			assert(id, "out of tradable items")
			DS.Update(p, function(d)
				d.Inventory.Owned[id] = true
			end)
			return id
		end
		local function owns(p, id)
			local d = DS.Get(p)
			return d ~= nil and d.Inventory.Owned[id] == true
		end
		local function savedOwns(userId, id)
			local record = profiles:GetAsync("Player_" .. userId)
			return record ~= nil and record.Data ~= nil and record.Data.Inventory.Owned[id] == true
		end
		local function savedPending(userId)
			local record = profiles:GetAsync("Player_" .. userId)
			return record and record.Data and record.Data.PendingTrades or {}
		end
		-- Opens a trade with one fresh item from each side; returns the session and the items.
		local function setUp(a, b)
			local itemA, itemB = freshItem(a), freshItem(b)
			local okR, requestId = Trade.Request(a, b.UserId)
			assert(okR, "request: " .. tostring(requestId))
			local okS, sessionId = Trade.Respond(b, requestId, true)
			assert(okS, "respond: " .. tostring(sessionId))
			assert(Trade.SetOffer(a, sessionId, { itemA }))
			assert(Trade.SetOffer(b, sessionId, { itemB }))
			return Trade.SessionOf(a), itemA, itemB
		end
		local function closedReason(p)
			local update = last(server, "TradeUpdate", p)
			return update and update.Closed and update.Reason or nil
		end

		local alpha = withLife(server, 8301, "Alpha", 30)
		local bravo = withLife(server, 8302, "Bravo", 30)
		local charlie = withLife(server, 8303, "Charlie", 30)
		task.wait(0.1)

		test("A trade is saved on both sides, then committed once in the ledger, then applied", function()
			local session, itemA, itemB = setUp(alpha, bravo)
			local okX, tradeId = Trade.Execute(session)
			ok(okX, "completed: " .. tostring(tradeId))
			eq(ledger:GetAsync(TradeLedger.Key(tradeId)).State, "Committed")
			ok(owns(bravo, itemA) and owns(alpha, itemB), "items swapped")
			ok(not owns(alpha, itemA) and not owns(bravo, itemB))
			eq(next(DS.Get(alpha).PendingTrades), nil, "no notes left behind")
			ok(table.find(DS.Get(alpha).ProcessedTrades, tradeId) and table.find(DS.Get(bravo).ProcessedTrades, tradeId), "both remember it")
			task.wait(0.1)
			ok(savedOwns(8301, itemB) and savedOwns(8302, itemA), "and it's saved")
			eq(closedReason(alpha), "Trade complete!")
		end)

		test("If a save fails before the commit, nothing is exchanged", function()
			local session, itemA, itemB = setUp(alpha, bravo)
			local retries = Config.SaveRetries
			Config.SaveRetries = 1
			profiles.Fail = function(method, key)
				return if method == "UpdateAsync" and key == "Player_8302" then "503: DataStore is down" else nil
			end
			cleanup(function()
				profiles.Fail = nil
				Config.SaveRetries = retries
			end)
			local writesBefore = ledger.Writes
			local okX, why = Trade.Execute(session)
			profiles.Fail = nil
			Config.SaveRetries = retries
			eq(okX, false)
			eq(why, "NotSaved")
			ok(owns(alpha, itemA) and owns(bravo, itemB), "everyone keeps their own items")
			eq(next(DS.Get(alpha).PendingTrades), nil)
			eq(next(DS.Get(bravo).PendingTrades), nil)
			eq(ledger.Writes, writesBefore, "the ledger was never asked")
			ok(closedReason(alpha):find("nothing was exchanged", 1, true), "both are told")
			ok(DS.SaveNow(alpha) and DS.SaveNow(bravo))
			eq(next(savedPending(8301)), nil, "and the saved note is gone too")
		end)

		test("While a trade is saving, nobody can change it, cancel it or start another", function()
			local session, itemA, itemB = setUp(alpha, bravo)
			profiles.Latency = function(method)
				return if method == "UpdateAsync" then 0.3 else 0
			end
			local finished, result = false, nil
			task.spawn(function()
				result = table.pack(Trade.Execute(session))
				finished = true
			end)
			cleanup(function()
				profiles.Latency = 0
				local wait = os.clock() + 5
				while not finished and os.clock() < wait do
					task.wait(0.05)
				end
			end)
			task.wait(0.1)
			eq(select(2, Trade.SetOffer(alpha, session.Id, {})), "Finishing")
			eq(select(2, Trade.SetReady(bravo, session.Id, session.Version, false)), "Finishing")
			eq(select(2, Trade.Cancel(alpha, session.Id)), "Finishing")
			eq(last(server, "TradeUpdate", alpha).Finishing, true, "the window says it's saving")
			eq(select(2, Trade.Request(alpha, charlie.UserId)), "AlreadyTrading")
			eq(select(2, Trade.Request(charlie, bravo.UserId)), "TheyAreTrading")
			local deadline = os.clock() + 5
			while not finished and os.clock() < deadline do
				task.wait(0.05)
			end
			profiles.Latency = 0
			ok(result and result[1], "then it completes: " .. tostring(result and result[2]))
			ok(owns(bravo, itemA) and owns(alpha, itemB))
		end)

		test("A player who leaves while it's saving: nothing is exchanged, and their next visit tidies up", function()
			local session, itemA, itemB = setUp(alpha, bravo)
			profiles.Latency = function(method)
				return if method == "UpdateAsync" then 0.3 else 0
			end
			local result = nil
			task.spawn(function()
				result = table.pack(Trade.Execute(session))
			end)
			cleanup(function()
				profiles.Latency = 0
				local wait = os.clock() + 5
				while not result and os.clock() < wait do
					task.wait(0.05)
				end
				if bravo.Parent == nil then -- failed before Bravo came back
					task.wait(0.5)
					bravo = server.addPlayer(8302, "Bravo")
					local loaded = os.clock() + 5
					while not DS.Get(bravo) and os.clock() < loaded do
						task.wait(0.05)
					end
				end
			end)
			task.wait(0.1)
			server.removePlayer(bravo)
			local deadline = os.clock() + 5
			while not result and os.clock() < deadline do
				task.wait(0.05)
			end
			task.wait(0.5) -- Bravo's final save
			profiles.Latency = 0
			eq(result and result[2], "NotSaved")
			ok(owns(alpha, itemA), "Alpha keeps the item")
			eq(next(DS.Get(alpha).PendingTrades), nil)
			ok(next(savedPending(8302)) ~= nil, "Bravo's save still has the note")
			bravo = server.addPlayer(8302, "Bravo")
			local tidy = os.clock() + 5
			while (not DS.Get(bravo) or next(DS.Get(bravo).PendingTrades) ~= nil) and os.clock() < tidy do
				task.wait(0.05)
			end
			eq(next(DS.Get(bravo).PendingTrades), nil, "cancelled when Bravo came back")
			ok(owns(bravo, itemB) and not owns(bravo, itemA), "nothing exchanged on Bravo's side either")
		end)

		test("If the ledger can't be reached, the trade waits safely and finishes once it can", function()
			local session, itemA, itemB = setUp(alpha, bravo)
			local attempts, resolveRetries, resolveDelay = Trade.LedgerAttempts, Trade.ResolveRetries, Trade.ResolveRetryDelay
			Trade.LedgerAttempts, Trade.ResolveRetries, Trade.ResolveRetryDelay = 1, 20, 0.2
			ledger.Fail = function(method)
				return if method == "UpdateAsync" then "503: DataStore is down" else nil
			end
			cleanup(function()
				ledger.Fail = nil
				local wait = os.clock() + 5
				while owns(alpha, itemA) and os.clock() < wait do
					task.wait(0.05)
				end
				Trade.LedgerAttempts, Trade.ResolveRetries, Trade.ResolveRetryDelay = attempts, resolveRetries, resolveDelay
			end)
			local okX, why = Trade.Execute(session)
			eq(okX, false)
			eq(why, "Pending")
			ok(closedReason(alpha):find("will finish", 1, true), "told it's saved and will finish")
			ok(owns(alpha, itemA) and owns(bravo, itemB), "nothing moved yet")
			eq(select(2, Trade.Request(alpha, charlie.UserId)), "TradeFinishing", "no new trade meanwhile")
			eq(select(2, Trade.Request(charlie, bravo.UserId)), "TheyAreTrading")
			ledger.Fail = nil
			local deadline = os.clock() + 5
			while owns(alpha, itemA) and os.clock() < deadline do
				task.wait(0.05)
			end
			Trade.LedgerAttempts, Trade.ResolveRetries, Trade.ResolveRetryDelay = attempts, resolveRetries, resolveDelay
			ok(owns(bravo, itemA) and owns(alpha, itemB), "finished in the background")
			eq(next(DS.Get(alpha).PendingTrades), nil)
			local told = false
			for _, note in ipairs(fired(server, "Notify", bravo)) do
				told = told or note.Text == "Your trade has finished saving."
			end
			ok(told, "both are told")
		end)

		-- Crashes: the first server stops right after the trade's saves.
		local function pendingTrade(a, b)
			local session, itemA, itemB = setUp(a, b)
			local attempts, resolveRetries = Trade.LedgerAttempts, Trade.ResolveRetries
			Trade.LedgerAttempts, Trade.ResolveRetries = 1, 0
			ledger.Fail = function(method)
				return if method == "UpdateAsync" then "503: DataStore is down" else nil
			end
			local okX, why = Trade.Execute(session)
			ledger.Fail = nil
			Trade.LedgerAttempts, Trade.ResolveRetries = attempts, resolveRetries
			assert(not okX and why == "Pending", "expected a pending trade, got " .. tostring(why))
			local tradeId = next(DS.Get(a).PendingTrades)
			return tradeId, itemA, itemB
		end
		local delta = withLife(server, 8311, "Delta", 30)
		local echo = withLife(server, 8312, "Echo", 30)
		local fox = withLife(server, 8321, "Fox", 30)
		local golf = withLife(server, 8322, "Golf", 30)
		task.wait(0.1)
		local cancelId, cancelA, cancelB = pendingTrade(delta, echo)
		local commitId, commitA, commitB = pendingTrade(fox, golf)
		-- The second one's ledger write did land just before the crash.
		eq(TradeLedger.Decide(ledger, commitId, "Committed"), "Committed")
		ok(savedPending(8311)[cancelId] and savedPending(8312)[cancelId], "both saves hold the first trade")
		ok(savedPending(8321)[commitId] and savedPending(8322)[commitId], "and the second")

		-- The first server is gone; its locks expire and the players join another server.
		local server2 = boot("trades-2", stores, function(config)
			config.SessionLockExpiry = 1
			config.LockRetryDelay = 0.2
		end)
		local DS2 = server2.require("ServerScriptService.Server.Services.DataService")
		local Boards2 = server2.require("ServerScriptService.Server.Services.LeaderboardService")
		local joined = {}
		for _, who in ipairs({ { 8311, "Delta" }, { 8312, "Echo" }, { 8321, "Fox" }, { 8322, "Golf" } }) do
			joined[who[1]] = server2.addPlayer(who[1], who[2])
		end
		local function settled(p)
			local d = DS2.Get(p)
			return d ~= nil and next(d.PendingTrades) == nil
		end
		local deadline = os.clock() + 10
		while os.clock() < deadline do
			local all = true
			for _, p in pairs(joined) do
				all = all and settled(p)
			end
			if all then
				break
			end
			task.wait(0.05)
		end
		local delta2, echo2, fox2, golf2 = joined[8311], joined[8312], joined[8321], joined[8322]
		local function owns2(p, id)
			return DS2.Get(p).Inventory.Owned[id] == true
		end

		test("Server stopped before the commit: both players get the trade cancelled, nothing exchanged", function()
			eq(next(DS2.Get(delta2).PendingTrades), nil)
			eq(next(DS2.Get(echo2).PendingTrades), nil)
			ok(owns2(delta2, cancelA) and owns2(echo2, cancelB), "everyone kept their own items")
			ok(not owns2(delta2, cancelB) and not owns2(echo2, cancelA))
			eq(ledger:GetAsync(TradeLedger.Key(cancelId)).State, "Cancelled")
			eq(TradeLedger.Decide(ledger, cancelId, "Committed"), "Cancelled", "the old server can't commit it late")
		end)

		test("Server stopped after the commit: both players get their items on their next join", function()
			eq(next(DS2.Get(fox2).PendingTrades), nil)
			ok(owns2(golf2, commitA) and owns2(fox2, commitB), "items swapped on both sides")
			ok(not owns2(fox2, commitA) and not owns2(golf2, commitB))
			ok(table.find(DS2.Get(fox2).ProcessedTrades, commitId), "remembered")
			local told = false
			for _, note in ipairs(fired(server2, "Notify", golf2)) do
				told = told or note.Text == "A trade from your last visit has finished."
			end
			ok(told, "told on joining")
			-- Fox trades the new item on; then an old copy of the note turns up.
			-- It must never apply again (that would hand the item back: a dupe).
			local completed = DS2.Get(fox2).Lifetime.TradesCompleted
			DS2.Update(fox2, function(d)
				d.Inventory.Owned[commitB] = nil
				d.PendingTrades[commitId] = { With = 8322, WithName = "Golf", Gives = { commitA }, Gets = { commitB }, Time = os.time() }
			end)
			local Trade2 = server2.require("ServerScriptService.Server.Services.TradeService")
			Trade2.Reconcile(fox2)
			eq(next(DS2.Get(fox2).PendingTrades), nil, "the stale note is dropped")
			eq(owns2(fox2, commitB), false, "the item traded on doesn't come back")
			eq(DS2.Get(fox2).Lifetime.TradesCompleted, completed, "and the trade isn't counted twice")
		end)

		test("The old server can't overwrite what the new one saved", function()
			DS.Update(delta, function(d)
				d.Coins = 999999 -- a change on the old server that must never reach the save
			end)
			eq(DS.SaveNow(delta), false, "its session lost the lock")
			ok(delta.KickedWith ~= nil, "and that player is asked to rejoin")
			eq(profiles:GetAsync("Player_8311").Lock.JobId, "trades-2", "the new server still holds it")
			ok(profiles:GetAsync("Player_8311").Data.Coins ~= 999999, "the stale change never got in")
			ok(owns2(delta2, cancelA))
		end)

		-- ==============================================================
		section("Phase 10: data erasure")
		local DataErasure = server2.require("ServerScriptService.Server.Lib.DataErasure")
		local Leaderboards = server2.require("ReplicatedStorage.Shared.Data.Leaderboards")
		test("Erasing a player removes their save and leaderboard entries, and nobody else's", function()
			DS2.Update(echo2, function(d)
				d.Lifetime.LivesCompleted = 2
			end)
			server2.removePlayer(echo2) -- leaving submits the scores and saves
			task.wait(0.3)
			local board = stores.Ordered[Leaderboards.StorePrefix .. "LivesCompleted"]
			eq(board.Real:GetAsync("8312"), 2, "on the board before")
			ok(profiles:GetAsync("Player_8312"), "saved before")
			local report = DataErasure.Erase(8312, stores.Service)
			eq(#report.Errors, 0, table.concat(report.Errors, "\n"))
			eq(#report.Removed, 1 + #Leaderboards.List)
			eq(profiles:GetAsync("Player_8312"), nil, "save removed")
			for _, b in ipairs(Leaderboards.List) do
				local s = stores.Ordered[Leaderboards.StorePrefix .. b.Id]
				eq(s and s.Real:GetAsync("8312"), nil, b.Id .. " entry removed")
			end
			ok(profiles:GetAsync("Player_8311"), "other players' saves are untouched")
			local record = ledger:GetAsync(TradeLedger.Key(cancelId))
			eq(record.State, "Cancelled", "the trade's outcome stays (it has no player ids in it)")
			ok(not mentions(record, "8312") and not mentions(record, "Echo"))
		end)

		test("Erasing someone who's playing: their server can't write the save back", function()
			local report = DataErasure.Erase(8321, stores.Service)
			eq(#report.Errors, 0)
			eq(DS2.SaveNow(fox2), false, "the next save is refused")
			ok(fox2.KickedWith ~= nil, "they're asked to rejoin")
			eq(profiles:GetAsync("Player_8321"), nil, "nothing came back")
			local _ = Boards2
		end)

		test("No errors on either server", function()
			eq(#server.errors, 0, table.concat(server.errors, "\n"))
			eq(#server2.errors, 0, table.concat(server2.errors, "\n"))
		end)
		server2.close()
		server.close()
	end
end
