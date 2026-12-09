--[[
	Phase 11 leak checks: nothing piles up while people play for a long time.
	Each check repeats the same round trip and compares the counts between
	the later rounds (the first round may build things that are then kept
	on purpose, like a screen built the first time it opens):
	  • handlers connected to anything that lives on: services, instances
	    still in the game, tag signals and the Signals modules expose;
	  • the game's threads that are still running (loops and waits);
	  • GUI objects, 3D instances and looping animations;
	  • and that players who leave are forgotten: once they've gone, no
	    table in any system still holds their Player object.
	Called from tests/run.luau.
]]

local task = require("@lune/task")
local App = require("./client_app")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section
	local V2 = H.Datatypes.Vector2.new

	-- Walking townspeople connect and disconnect a handler on each walk, so
	-- their counts depend on the moment. They're left out of comparisons.
	local function steady(report)
		local out = {}
		for label, n in pairs(report) do
			if not label:find("World.NPCs.", 1, true) then
				out[label] = n
			end
		end
		return out
	end
	local function steadyCounts(app)
		task.wait(0.6) -- let fades, pops and throttled pushes finish
		local counts = app.counts()
		counts.Connections = steady(counts.Connections)
		counts.ServerConnections = steady(counts.ServerConnections)
		return counts
	end

	section("Phase 11 leaks: a long session on one device")
	local server = App.newServer(H, "leak-ui")
	local app = App.boot(H, server, 9501, "Lee", { World = true })
	local Settings = app.controller("SettingsController")
	app.startLife("Lee")

	-- Every screen, panel and dialog once, then back to the decision screen.
	local function tour()
		local UI = app.UI
		local hud = app.screen("Game").HUD
		for _, id in ipairs({ "People", "Lifestyle", "Money", "Future", "Stats", "Circle" }) do
			app.click(hud:FindFirstChild(id, true), 0.3)
			ok(UI.CurrentPanel() ~= nil or UI.Current() ~= "Game", id .. " opened something")
			UI.ClosePanel()
			if UI.Current() ~= "Game" then
				UI.Show("Game")
			end
			task.wait(0.3)
		end
		app.click(hud:FindFirstChild("Explore", true), 0.5)
		eq(UI.Current(), "Explore", "exploring")
		UI.Back()
		task.wait(0.4)
		app.click(app.screen("Game").HUD:FindFirstChild("Menu", true), 0.4)
		eq(UI.Current(), "Menu")
		for _, text in ipairs({ "Shop", "My Items", "Achievements", "Leaderboards", "Life History", "Settings", "Help", "Credits", "Play With Friends", "Explore Lifeville" }) do
			app.click(app.button(app.screen("Menu"), text), 0.5)
			ok(UI.Current() ~= "Menu", text .. " opened")
			if text == "Shop" then
				-- An item's preview (a 3D avatar in a ViewportFrame), then close it.
				app.click(app.screen("Shop"):FindFirstChild("Item_Acc_Cap", true), 0.4)
				ok(UI.GetOverlay():FindFirstChild("ItemModal"), "item preview")
				UI.ClosePanel()
				task.wait(0.3)
			elseif text == "Settings" then
				for _, mode in ipairs({ "Low", "High", "Auto" }) do
					Settings.Set("Graphics", mode)
					task.wait(0.15)
				end
				Settings.Set("UIScale", 1.2)
				task.wait(0.2)
				Settings.Set("UIScale", 1)
				Settings.Set("ReduceAnimations", true)
				task.wait(0.1)
				Settings.Set("ReduceAnimations", false)
				task.wait(0.2)
			end
			if UI.Current() == "Explore" then
				UI.Back()
				task.wait(0.4)
			end
			if UI.Current() ~= "Menu" then
				UI.Show("Menu")
			end
			task.wait(0.4)
		end
		for _, text in ipairs({ "Profile", "Notifications", "Daily Reward" }) do
			app.click(app.button(app.screen("Menu"), text), 0.5)
			UI.ClosePanel()
			task.wait(0.3)
		end
		-- Turn the device to portrait and back: every screen is rebuilt.
		app.gui.CYL_Main.AbsoluteSize = V2(720, 1280)
		task.wait(0.3)
		app.gui.CYL_Main.AbsoluteSize = V2(1280, 720)
		task.wait(0.3)
		app.click(app.button(app.screen("Menu"), "Play as"), 0.8)
		eq(UI.Current(), "Game", "back to the decisions")
	end

	test("Visiting every screen, panel and setting again and again leaves nothing behind", function()
		tour()
		local first = steadyCounts(app)
		tour()
		local second = steadyCounts(app)
		tour()
		local third = steadyCounts(app)
		local grew = App.diff(second, third)
		ok(grew == "", "these grew between the 2nd and 3rd visits:\n" .. grew)
		ok(first.Gui > 1000, "the screens were built") -- (a sanity check on the tour itself)
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	test("Making decisions doesn't pile up handlers or threads", function()
		-- Screens show the life as it grows (more people, more story), so
		-- GUI objects may grow here; handlers and threads must not.
		for _ = 1, 3 do
			app.decide()
			app.continue()
		end
		local before = steadyCounts(app)
		for _ = 1, 4 do
			app.decide()
			app.continue()
		end
		local after = steadyCounts(app)
		before.Gui, after.Gui, before.World, after.World = 0, 0, 0, 0
		-- The decision screen's own cards are rebuilt for each scenario.
		local function withoutCards(report)
			local out = {}
			for label, n in pairs(report) do
				if not label:find("CYL_Main.Root.Game.", 1, true) then
					out[label] = n
				end
			end
			return out
		end
		before.Connections, after.Connections = withoutCards(before.Connections), withoutCards(after.Connections)
		local grew = App.diff(before, after)
		ok(grew == "", "these grew over 4 more decisions:\n" .. grew)
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	server.close()

	-- ==================================================================
	section("Phase 11 leaks: players coming and going on a long-running server")
	local hub = App.newServer(H, "leak-hub")
	local R = App.remotes(hub)
	local DS = hub.require("ServerScriptService.Server.Services.DataService")
	local CityEvents = hub.require("ServerScriptService.Server.Services.CityEventService")
	local WorldService = hub.require("ServerScriptService.Server.Services.WorldService")

	-- Six players join, use most systems through the real remotes, and leave.
	local nextId = 9600
	local function visit()
		local players = {}
		for i = 1, 6 do
			nextId += 1
			players[i] = hub.addPlayer(nextId, "Visitor" .. i)
		end
		task.wait(0.3)
		for i, p in ipairs(players) do
			R.invoke(p, "GetData")
			R.invoke(p, "StartNewLife", "Slot1", "Visitor" .. i, true)
			DS.Update(p, function(d)
				d.Coins += 500
			end)
		end
		for _, p in ipairs(players) do
			for _ = 1, 2 do
				R.decide(p)
			end
			R.invoke(p, "MeetPeople", "Friend")
			R.invoke(p, "ShopBuy", "Acc_Cap")
			R.invoke(p, "ShopEquip", "Acc_Cap")
			R.invoke(p, "ClaimDaily")
			R.invoke(p, "GetLeaderboard", "LivesCompleted", "Global")
			R.invoke(p, "GetProfile", players[1].UserId)
			R.invoke(p, "GetLifeCards")
			R.invoke(p, "UpdateSettings", { MusicVolume = 0.3 })
			-- A walk to the school and a world action there.
			local spot = WorldService.SpotParts("School_Study")[1]
			hub.spawnCharacter(p, spot.Position + H.Datatypes.Vector3.new(0, 0.5, 0))
			R.invoke(p, "WorldAction", "School_Study")
		end
		-- Life Circles, a group decision, a trade and a city event.
		R.circle(players[1], players[2])
		R.circle(players[1], players[3])
		R.invoke(players[1], "PartyStartEvent")
		local session = R.trade(players[4], players[5])
		if session then
			R.invoke(players[4], "TradeSetOffer", session, { "Acc_Cap" })
		end
		local started, event = CityEvents.Trigger()
		if started then
			R.invoke(players[6], "CityEventRespond", event.EventId, true)
		end
		task.wait(0.3)
		local names = {}
		for _, p in ipairs(players) do
			names[p] = p.Name
			hub.removePlayer(p)
		end
		task.wait(1.2) -- final saves and session-lock releases
		return names
	end

	test("Players joining and leaving again and again leave no handlers or threads behind", function()
		visit()
		task.wait(0.5)
		local function counts()
			local connections, connectionTotal = hub.connections()
			local _, threadTotal = hub.threads()
			return steady(connections), connectionTotal, threadTotal, #hub.workspace:GetDescendants()
		end
		visit()
		local c2, _, t2, w2 = counts()
		visit()
		local c3, _, t3, w3 = counts()
		local grew = App.changes(c2, c3)
		ok(#grew == 0, "connections that grew:\n" .. table.concat(grew, "\n"))
		eq(t3, t2, "threads still running")
		eq(w3, w2, "3D instances")
	end)

	test("Players who leave are forgotten by every server system", function()
		local held = setmetatable({}, { __mode = "k" })
		for player, name in pairs(visit()) do
			held[player] = name
		end
		hub.forgetRemoteLogs() -- the test harness's own record of what was sent
		local forgotten = H.collectGarbage(function()
			return next(held) == nil
		end)
		local names = {}
		for _, name in pairs(held) do
			table.insert(names, name)
		end
		ok(forgotten, "still held after leaving: " .. table.concat(names, ", "))
		for _, e in ipairs(hub.errors) do
			ok(false, e)
		end
	end)

	hub.close()
end
