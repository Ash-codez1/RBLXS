--[[
	Phase 11 stress test: a full server. Eight players, each with the real
	client running, do a bit of everything at once for a while, as fast as
	the request limits allow:
	  • four of them play decisions through their own screens (tapping cards),
	    with invite cards and trade requests from the others popping up;
	  • the other four call the real remotes directly, like a fast player:
	    decisions, people, lifestyle, money, the shop, Life Circles and group
	    votes, trades, daily rewards, leaderboards, profiles and settings.
	Then everyone leaves. Checked during and after:
	  • no script errors anywhere, and no request handler failing;
	  • every client's copy of its data is exactly the server's;
	  • nothing is created or lost: 24 unique items are each owned by exactly
	    one player at the end, whatever trades happened; nothing equipped is
	    missing from its owner's items;
	  • Coins are never negative and every stat stays between 0 and 100;
	  • Life Circles agree with themselves;
	  • on leaving, every save is written and every session lock released.
	Called from tests/run.luau.
]]

local task = require("@lune/task")
local App = require("./client_app")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section

	section("Phase 11 stress: eight players in one server")
	local server, store = App.newServer(H, "stress")
	local R = App.remotes(server)
	local DS = server.require("ServerScriptService.Server.Services.DataService")
	local Party = server.require("ServerScriptService.Server.Services.PartyService")
	local Trade = server.require("ServerScriptService.Server.Services.TradeService")
	local Catalog = server.require("ReplicatedStorage.Shared.Data.Catalog")
	local Lifestyle = server.require("ReplicatedStorage.Shared.Data.Lifestyle")
	local DataTemplate = server.require("ReplicatedStorage.Shared.Data.DataTemplate")
	local rng = H.Random.new(20261204)

	local COUNT = 8
	local UI_PLAYERS = 4 -- players 1–4 tap through their screens; 5–8 call remotes
	local SECONDS = 14 -- how long everyone plays

	local roster = {}
	for i = 1, COUNT do
		roster[i] = { UserId = 9700 + i, Name = "Player" .. i }
	end
	local apps = {}
	for i, who in ipairs(roster) do
		local others = {}
		for j, other in ipairs(roster) do
			if j ~= i then
				table.insert(others, other)
			end
		end
		apps[i] = App.boot(H, server, who.UserId, who.Name, { Others = others })
	end

	-- 24 items that exist exactly once (three per player), and a few others
	-- anyone may buy in the shop.
	local tradable = {}
	for _, entry in ipairs(Catalog.Items) do
		if Catalog.IsTradable(entry) then
			table.insert(tradable, entry.Id)
		end
	end
	table.sort(tradable)
	local buyable, unique, isUnique = {}, {}, {}
	for k, id in ipairs(tradable) do
		if k <= 4 then
			table.insert(buyable, id)
		elseif #unique < COUNT * 3 then
			table.insert(unique, id)
			isUnique[id] = true
		end
	end
	assert(#unique == COUNT * 3, "not enough tradable items for the stress test")

	for i, app in ipairs(apps) do
		DS.Update(app.player, function(d)
			d.Coins = 4000
			for k = 1, 3 do
				d.Inventory.Owned[unique[(i - 1) * 3 + k]] = true
			end
		end)
	end
	task.wait(0.4)
	for i, app in ipairs(apps) do
		if i <= UI_PLAYERS then
			app.startLife(app.name)
		else
			R.invoke(app.player, "StartNewLife", "Slot1", app.name, true)
		end
	end

	local stats = { Decisions = 0, UiDecisions = 0, Trades = 0, Circles = 0, Votes = 0, Purchases = 0, Refused = {} }
	local function refused(reason)
		local key = tostring(reason)
		stats.Refused[key] = (stats.Refused[key] or 0) + 1
	end
	local stopAt = 0
	local running = 0

	-- ===== Players 1–4: tap through their own screens =====
	local function uiPlayer(app)
		running += 1
		local UI = app.UI
		while os.clock() < stopAt do
			-- Something popped up (an invite card is not in the way; a panel
			-- someone else opened for us, like a trade window, is): close it.
			if UI.CurrentPanel() then
				UI.ClosePanel()
				task.wait(0.2)
			end
			if UI.Current() ~= "Game" then
				if UI.Current() == "Menu" and app.button(app.screen("Menu"), "Play as") then
					app.click(app.button(app.screen("Menu"), "Play as"), 0.5)
				else
					UI.Show("Menu")
					task.wait(0.4)
				end
			elseif app.Decision.GetMode() == "Scenario" then
				local okDecide = pcall(app.decide)
				if okDecide then
					stats.UiDecisions += 1
					app.continue()
				else
					task.wait(0.2)
				end
			elseif app.Decision.GetMode() == "Outcome" then
				app.continue()
			else
				-- The end of a life, or a message: back to the menu and on.
				if app.life() and app.life().Completed then
					R.invoke(app.player, "StartNewLife", "Slot1", app.name, true)
					UI.Show("Menu")
				end
				task.wait(0.3)
			end
		end
		running -= 1
	end

	-- ===== Players 5–8: call the remotes directly =====
	local remotePlayers = {}
	for i = UI_PLAYERS + 1, COUNT do
		table.insert(remotePlayers, apps[i])
	end
	local seen = {} -- [player] = { [payload id] = true } invites, requests and votes handled

	local function latestNew(player, remoteName: string, idField: string)
		local payload = R.last(player, remoteName)
		local id = payload and payload[idField]
		if id == nil then
			return nil
		end
		seen[player] = seen[player] or {}
		local key = remoteName .. ":" .. tostring(id)
		if seen[player][key] then
			return nil
		end
		seen[player][key] = true
		return payload
	end

	local function ownedUnique(player)
		local list = {}
		for _, id in ipairs(unique) do
			if DS.Get(player).Inventory.Owned[id] then
				table.insert(list, id)
			end
		end
		return list
	end

	local function remotePlayer(app)
		running += 1
		local p = app.player
		local function anyOther()
			local everyone = {}
			for _, other in ipairs(apps) do
				if other ~= app then
					table.insert(everyone, other.player)
				end
			end
			return everyone[rng:NextInteger(1, #everyone)]
		end
		local function call(name: string, ...)
			local results = table.pack(R.invoke(p, name, ...))
			if results[1] ~= true then
				refused(name .. ":" .. tostring(results[2]))
			end
			return table.unpack(results, 1, results.n)
		end
		while os.clock() < stopAt do
			-- First, answer what others sent.
			local invite = latestNew(p, "PartyInviteReceived", "InviteId")
			if invite then
				if call("PartyRespond", invite.InviteId, rng:NextNumber() < 0.7) == true then
					stats.Circles += 1
				end
			end
			local vote = latestNew(p, "GroupEvent", "EventId")
			if vote then
				local open = {}
				for _, choice in ipairs(vote.Choices or {}) do
					if not choice.Locked then
						table.insert(open, choice.Id)
					end
				end
				if #open > 0 and call("PartyVote", vote.EventId, open[rng:NextInteger(1, #open)]) == true then
					stats.Votes += 1
				end
			end
			local request = latestNew(p, "TradeRequest", "RequestId")
			if request then
				call("TradeRespond", request.RequestId, rng:NextNumber() < 0.7)
			end
			local window = R.last(p, "TradeUpdate")
			if window and not window.Closed and Trade.SessionOf(p) then
				if #window.Mine == 0 and rng:NextNumber() < 0.6 then
					local mine = ownedUnique(p)
					if #mine > 0 then
						call("TradeSetOffer", window.SessionId, { mine[rng:NextInteger(1, #mine)] })
					end
				elseif not window.MyReady then
					call("TradeReady", window.SessionId, window.Version, true)
				end
			end

			-- Then do something.
			local roll = rng:NextInteger(1, 100)
			if roll <= 34 then
				local outcome, why = R.decide(p, function(n)
					return rng:NextInteger(1, n)
				end)
				if outcome then
					stats.Decisions += 1
					if outcome.LifeCompleted then
						call("StartNewLife", "Slot1", app.name, true)
					end
				else
					refused("Decide:" .. tostring(why))
				end
			elseif roll <= 44 then
				local life = DS.GetActiveLife(p)
				if life and #life.People > 0 then
					local kinds = { "Talk", "Time", "Gift" }
					call("Interact", life.People[rng:NextInteger(1, #life.People)].Id, kinds[rng:NextInteger(1, 3)])
				else
					call("MeetPeople", "Friend")
				end
			elseif roll <= 48 then
				call("SetFocus", Lifestyle.Order[rng:NextInteger(1, #Lifestyle.Order)])
			elseif roll <= 52 then
				call(if rng:NextNumber() < 0.5 then "Invest" else "Withdraw", rng:NextInteger(1, 50))
			elseif roll <= 60 then
				local item = buyable[rng:NextInteger(1, #buyable)]
				if call("ShopBuy", item) == true then
					stats.Purchases += 1
				end
				call("ShopEquip", item)
			elseif roll <= 63 then
				-- Wear one of the unique items (it may get traded away later).
				local mine = ownedUnique(p)
				if #mine > 0 then
					call("ShopEquip", mine[rng:NextInteger(1, #mine)])
				end
			elseif roll <= 71 then
				local partyRoll = rng:NextNumber()
				if partyRoll < 0.5 then
					call("PartyInvite", anyOther().UserId)
				elseif partyRoll < 0.75 then
					call("PartyStartEvent")
				elseif partyRoll < 0.85 then
					call("PartyLeave")
				else
					call("GetPartyState")
				end
			elseif roll <= 82 then
				if Trade.SessionOf(p) then
					if rng:NextNumber() < 0.1 then
						call("TradeCancel", Trade.SessionOf(p).Id)
					end
				elseif rng:NextNumber() < 0.35 then
					call("TradeRequestSend", anyOther().UserId)
				end
			elseif roll <= 86 then
				call("ClaimDaily")
			elseif roll <= 94 then
				local lookRoll = rng:NextInteger(1, 3)
				if lookRoll == 1 then
					call("GetLeaderboard", "LivesCompleted", if rng:NextNumber() < 0.5 then "Global" else "Friends")
				elseif lookRoll == 2 then
					call("GetProfile", anyOther().UserId)
				else
					call("GetLifeCards")
				end
			else
				call("UpdateSettings", { MusicVolume = rng:NextInteger(0, 10) / 10 })
			end
			task.wait(rng:NextNumber(0.05, 0.2))
		end
		running -= 1
	end

	local function deepDiff(a, b, path: string): string?
		if type(a) ~= type(b) then
			return ("%s: %s vs %s"):format(path, tostring(a), tostring(b))
		end
		if type(a) ~= "table" then
			if a ~= b and not (a ~= a and b ~= b) then
				return ("%s: %s vs %s"):format(path, tostring(a), tostring(b))
			end
			return nil
		end
		for key, value in pairs(a) do
			local found = deepDiff(value, b[key], path .. "." .. tostring(key))
			if found then
				return found
			end
		end
		for key, value in pairs(b) do
			if a[key] == nil then
				return ("%s.%s: missing vs %s"):format(path, tostring(key), tostring(value))
			end
		end
		return nil
	end

	local everyoneErrors = function()
		local all = {}
		for _, app in ipairs(apps) do
			for _, e in ipairs(app.client.errors) do
				table.insert(all, app.name .. ": " .. e)
			end
		end
		for _, e in ipairs(server.errors) do
			table.insert(all, "server: " .. e)
		end
		for _, w in ipairs(server.warnings) do
			if w:find("handler error") then
				table.insert(all, "server: " .. w)
			end
		end
		for _, e in ipairs(H.eventErrors) do
			table.insert(all, "event: " .. e)
		end
		return all
	end

	test("Eight players playing at once: no errors, and the server keeps up", function()
		stopAt = os.clock() + SECONDS
		for i, app in ipairs(apps) do
			task.spawn(if i <= UI_PLAYERS then uiPlayer else remotePlayer, app)
		end
		-- Two trades are arranged in the middle of it all (the players
		-- around them keep going, and may get in the way).
		local function arrangedTrade(a, b)
			task.wait(1.5)
			for _ = 1, 3 do
				local session = R.trade(a.player, b.player)
				if session then
					local mineA, mineB = ownedUnique(a.player), ownedUnique(b.player)
					R.invoke(a.player, "TradeSetOffer", session, { mineA[1] })
					R.invoke(b.player, "TradeSetOffer", session, { mineB[1] })
					task.wait(0.3)
					local version = (R.last(a.player, "TradeUpdate") or {}).Version
					R.invoke(a.player, "TradeReady", session, version, true)
					R.invoke(b.player, "TradeReady", session, version, true)
					task.wait(Trade.CountdownSeconds + 1)
					local result = R.last(a.player, "TradeUpdate")
					if result and result.Completed then
						return
					end
				end
				task.wait(2)
			end
		end
		task.spawn(arrangedTrade, apps[5], apps[6])
		task.spawn(arrangedTrade, apps[7], apps[8])
		task.wait(0.5)
		local errors = {}
		while running > 0 or os.clock() < stopAt do
			errors = everyoneErrors()
			if #errors > 0 then
				stopAt = 0 -- stop everyone at the first error
				break
			end
			task.wait(0.5)
		end
		while running > 0 do
			task.wait(0.1)
		end
		ok(#errors == 0, table.concat(errors, "\n"))
		print(("    (%d decisions by remote, %d tapped; %d circle joins, %d votes, %d purchases)"):format(stats.Decisions, stats.UiDecisions, stats.Circles, stats.Votes, stats.Purchases))
		local reasons = {}
		for reason, n in pairs(stats.Refused) do
			table.insert(reasons, { reason, n })
		end
		table.sort(reasons, function(a, b)
			return a[2] > b[2]
		end)
		for i = 1, math.min(12, #reasons) do
			print(("      refused %4d × %s"):format(reasons[i][2], reasons[i][1]))
		end
		ok(stats.Decisions >= 20, "remote players made decisions: " .. stats.Decisions)
		ok(stats.UiDecisions >= 8, "players tapping made decisions: " .. stats.UiDecisions)
		ok(stats.Circles >= 1, "someone joined a Life Circle")
	end)

	test("Trades finish or cancel cleanly, and nothing is created or lost", function()
		-- Let open trades count down and finish, then cancel the rest.
		task.wait(Trade.CountdownSeconds + 1)
		for _, app in ipairs(apps) do
			local session = Trade.SessionOf(app.player)
			if session then
				R.invoke(app.player, "TradeCancel", session.Id)
			end
		end
		task.wait(0.5)
		for _, app in ipairs(apps) do
			eq(Trade.SessionOf(app.player), nil, app.name .. " has no trade open")
		end
		local owners = {}
		for _, id in ipairs(unique) do
			owners[id] = {}
		end
		for _, app in ipairs(apps) do
			local data = DS.Get(app.player)
			for id in pairs(data.Inventory.Owned) do
				if isUnique[id] then
					table.insert(owners[id], app.name)
				end
			end
			for slot, id in pairs(data.Inventory.Equipped) do
				ok(data.Inventory.Owned[id], ("%s wears %s (%s) and owns it"):format(app.name, tostring(id), slot))
			end
		end
		local moved = 0
		for k, id in ipairs(unique) do
			eq(#owners[id], 1, id .. " is owned by exactly one player: " .. table.concat(owners[id], ", "))
			if owners[id][1] ~= roster[math.ceil(k / 3)].Name then
				moved += 1
			end
		end
		local completed = 0
		for _, fired in ipairs(server.remote("TradeUpdate").Fired) do
			if fired.Args[1].Completed then
				completed += 1
			end
		end
		print(("    (%d trades completed; %d of the unique items changed hands)"):format(completed / 2, moved))
		ok(completed >= 2, "at least one trade went through")
		ok(moved >= 2, "items changed hands")
	end)

	test("Everyone's numbers stay in range and Life Circles agree", function()
		for _, app in ipairs(apps) do
			local data = DS.Get(app.player)
			ok(data.Coins >= 0 and data.Coins == math.floor(data.Coins), app.name .. " coins: " .. tostring(data.Coins))
			local life = DS.GetActiveLife(app.player)
			ok(life, app.name .. " has a life")
			for stat, value in pairs(life.Stats) do
				ok(value >= 0 and value <= 100, ("%s %s = %s"):format(app.name, stat, tostring(value)))
			end
			ok(life.Money == life.Money and math.abs(life.Money) < 1e12, app.name .. " money is a number")
			local party = Party.PartyOf(app.player)
			if party then
				ok(table.find(party.Members, app.player), app.name .. "'s circle lists them")
				for _, member in ipairs(party.Members) do
					eq(Party.PartyOf(member), party, member.Name .. " is in the same circle")
				end
			end
		end
	end)

	test("Every client's copy of its data is exactly the server's", function()
		task.wait(1)
		for _, app in ipairs(apps) do
			local difference = deepDiff(DS.Snapshot(app.player), app.Data.Get(), app.name)
			ok(difference == nil, tostring(difference))
		end
	end)

	test("When everyone leaves, every save is written and every lock released", function()
		local expected = {}
		for _, app in ipairs(apps) do
			expected[app.userId] = DataTemplate.Upgrade and DS.Get(app.player).Coins
		end
		for _, app in ipairs(apps) do
			server.removePlayer(app.player)
		end
		task.wait(1.5)
		for _, app in ipairs(apps) do
			local record = store:GetAsync("Player_" .. app.userId)
			ok(record and record.Data, app.name .. " was saved")
			eq(record.Lock, nil, app.name .. "'s session lock is released")
			eq(record.Data.Coins, expected[app.userId], app.name .. "'s coins were saved")
		end
		local errors = everyoneErrors()
		ok(#errors == 0, table.concat(errors, "\n"))
	end)

	server.close()
end
