--[[
	Phase 11 end-to-end session. One player (Ava) plays a full session
	through the real client on server A, using every system: the tutorial,
	a new life and decisions through the UI, the daily reward, the Shop (buy
	through the item preview and its confirm dialog), settings, people and
	lifestyle, money, the town, a Life Circle and a trade with a friend
	(Ben), and a leaderboard. Then Ava leaves, server A shuts down, and Ava
	joins server B (same DataStore) with a fresh client. Checked there:
	  • the saved data is exactly what Ava had when leaving;
	  • the new client shows it: "Play as Ava", the coins, the item from the
	    trade, the settings, no tutorial again;
	  • the life carries on from the same decision.
	Called from tests/run.luau.
]]

local task = require("@lune/task")
local App = require("./client_app")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section

	local function diff(a, b, path, out)
		out = out or {}
		path = path or "data"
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

	section("Phase 11: a full session through every system, then rejoining on another server")
	local serverA, store = App.newServer(H, "session-A")
	local ava = App.boot(H, serverA, 9901, "Ava", { World = true, Others = { { UserId = 9902, Name = "Ben" } } })
	local ben = App.boot(H, serverA, 9902, "Ben", { World = true, Others = { { UserId = 9901, Name = "Ava" } } })
	local R = App.remotes(serverA)
	local DS = ava.DataService
	local TU = serverA.require("ReplicatedStorage.Shared.Util.TableUtil")
	local Catalog = serverA.require("ReplicatedStorage.Shared.Data.Catalog")
	local Trade = serverA.require("ServerScriptService.Server.Services.TradeService")
	local Party = serverA.require("ServerScriptService.Server.Services.PartyService")
	local UI = ava.UI
	local before, lifeBefore

	test("The tutorial shows on a first visit, and skipping it is remembered", function()
		local tip = ava.gui.CYL_Overlay.Root:FindFirstChild("TutorialTip", true)
		ok(tip ~= nil, "a tutorial tip on the first visit")
		ava.click(ava.gui.CYL_Overlay.Root:FindFirstChild("SkipTutorial", true), 0.5)
		eq(DS.Get(ava.player).Tutorial.Completed, true, "saved as done")
	end)

	test("A new life and three decisions, all through the UI", function()
		ava.startLife("Ava")
		eq(UI.Current(), "Game")
		for _ = 1, 3 do
			ava.decide()
			ava.continue()
		end
		local life = ava.life()
		ok(life and #life.Decisions >= 3, "three decisions made")
	end)

	test("The daily reward is claimed from its screen", function()
		ava.click(ava.screen("Game").HUD:FindFirstChild("Menu", true), 0.5)
		eq(UI.Current(), "Menu")
		local coinsBefore = DS.Get(ava.player).Coins
		ava.click(ava.button(ava.screen("Menu"), "Daily Reward"), 0.5)
		local claim = UI.GetOverlay():FindFirstChild("Claim", true)
		ok(claim ~= nil, "a Claim button")
		ava.click(claim, 0.6)
		local d = DS.Get(ava.player)
		ok(d.Coins > coinsBefore, ("coins went up (%d → %d)"):format(coinsBefore, d.Coins))
		eq(d.Daily.Streak, 1, "a one-day streak")
		UI.ClosePanel()
		task.wait(0.3)
	end)

	test("An item is bought in the Shop through its preview and confirm dialog", function()
		DS.Update(ava.player, function(d)
			d.Coins += 1000
		end)
		task.wait(0.3)
		ava.click(ava.button(ava.screen("Menu"), "Shop"), 0.5)
		eq(UI.Current(), "Shop")
		ava.click(ava.screen("Shop"):FindFirstChild("Item_Acc_Cap", true), 0.4)
		local modal = UI.GetOverlay():FindFirstChild("ItemModal")
		ok(modal ~= nil, "the item preview")
		local buy = modal and modal:FindFirstChild("Buy", true)
		ok(buy ~= nil, "a Buy button")
		task.spawn(function()
			buy.Activated:Fire()
		end)
		task.wait(0.4)
		local confirm = UI.GetOverlay():FindFirstChild("ConfirmModal", true)
		ok(confirm ~= nil, "a confirm dialog")
		ava.click(ava.button(confirm, "Buy"), 0.6)
		local d = DS.Get(ava.player)
		ok(d.Inventory.Owned.Acc_Cap, "owned")
		eq(d.Inventory.Equipped[Catalog.Get("Acc_Cap").Slot], "Acc_Cap", "and equipped")
		UI.ClosePanel()
		task.wait(0.3)
		UI.Back()
		task.wait(0.4)
	end)

	test("Settings changed in the Settings screen are saved", function()
		local Settings = ava.controller("SettingsController")
		ava.click(ava.button(ava.screen("Menu"), "Settings"), 0.5)
		eq(UI.Current(), "Settings")
		Settings.Set("MusicVolume", 0.3)
		Settings.Set("ReduceAnimations", true)
		Settings.Set("Graphics", "Low")
		task.wait(1.5) -- settings are sent in one batch after a moment
		local saved = DS.Get(ava.player).Settings
		eq(saved.MusicVolume, 0.3)
		eq(saved.ReduceAnimations, true)
		eq(saved.Graphics, "Low")
		UI.Back()
		task.wait(0.4)
	end)

	test("The town, people, lifestyle and a leaderboard", function()
		-- In town, standing at the classroom desk.
		local WS = serverA.require("ServerScriptService.Server.Services.WorldService")
		serverA.spawnCharacter(ava.player, WS.SpotParts("School_Study")[1].Position + H.Datatypes.Vector3.new(0, 0.5, 0))
		task.wait(0.2)
		local okAction, why = R.invoke(ava.player, "WorldAction", "School_Study")
		ok(okAction, "studied at school in town: " .. tostring(why))
		-- A life has a few actions between decisions, so a decision before each.
		local function nextDecision()
			local outcome, reason = R.decide(ava.player)
			ok(outcome ~= nil, "a decision: " .. tostring(reason))
		end
		nextDecision()
		local okMeet, meetWhy = R.invoke(ava.player, "MeetPeople", "Friend")
		ok(okMeet, "met someone: " .. tostring(meetWhy))
		nextDecision()
		local life = DS.Get(ava.player).Slots[DS.Get(ava.player).ActiveSlot]
		local person = life.People[1]
		ok(person ~= nil, "someone in the life")
		if person then
			local okTalk, talkWhy = R.invoke(ava.player, "Interact", person.Id, "Talk")
			ok(okTalk, "talked to " .. tostring(person.Name) .. ": " .. tostring(talkWhy))
		end
		nextDecision()
		local Lifestyle = serverA.require("ReplicatedStorage.Shared.Data.Lifestyle")
		ok((R.invoke(ava.player, "SetFocus", Lifestyle.Order[2])), "a lifestyle focus")
		local okBoard, board = R.invoke(ava.player, "GetLeaderboard", "LivesCompleted", "Global")
		ok(okBoard and type(board) == "table", "a leaderboard: " .. tostring(board))
	end)

	test("A Life Circle and a trade with a friend", function()
		ben.startLife("Ben")
		ok(R.circle(ava.player, ben.player), "Ben joined Ava's circle")
		task.wait(0.4)
		local circle = ava.controller("PartyController").Get()
		ok(circle and circle.Members and #circle.Members == 2, "Ava's client shows a circle of two")
		ok(Party.PartyOf(ben.player) ~= nil, "the server agrees")

		-- Ben has a tradable item Ava doesn't.
		local gift
		for _, item in ipairs(Catalog.Items) do
			if Catalog.IsTradable(item) and item.Id ~= "Acc_Cap" then
				gift = item
				break
			end
		end
		DS.Update(ben.player, function(d)
			d.Inventory.Owned[gift.Id] = true
		end)
		task.wait(Trade.RequestCooldown or 0.2)
		local session = R.trade(ava.player, ben.player)
		ok(session ~= nil, "a trade window opened")
		R.invoke(ava.player, "TradeSetOffer", session, { "Acc_Cap" })
		R.invoke(ben.player, "TradeSetOffer", session, { gift.Id })
		task.wait(0.3)
		local version = (R.last(ava.player, "TradeUpdate") or {}).Version
		R.invoke(ava.player, "TradeReady", session, version, true)
		R.invoke(ben.player, "TradeReady", session, version, true)
		task.wait(Trade.CountdownSeconds + 1)
		local result = R.last(ava.player, "TradeUpdate")
		ok(result and result.Completed, "the trade completed")
		local a, b = DS.Get(ava.player), DS.Get(ben.player)
		ok(a.Inventory.Owned[gift.Id] and not a.Inventory.Owned.Acc_Cap, "Ava has Ben's item, and not her cap")
		ok(b.Inventory.Owned.Acc_Cap and not b.Inventory.Owned[gift.Id], "Ben has the cap")
		eq(a.Inventory.Equipped[Catalog.Get("Acc_Cap").Slot], nil, "a traded item isn't left equipped")
		lifeBefore = { Key = a.ActiveSlot, Gift = gift.Id }
	end)

	test("No errors anywhere during the session", function()
		task.wait(0.6)
		local good, errors = ava.noErrors()
		ok(good, errors)
		local goodBen, errorsBen = ben.noErrors()
		ok(goodBen, errorsBen)
		before = TU.DeepCopy(DS.Get(ava.player))
	end)

	test("Leaving saves it all; rejoining on another server shows the same game", function()
		serverA.removePlayer(ava.player)
		ava.client.close()
		task.wait(0.3)
		local record = store:GetAsync("Player_9901")
		ok(record ~= nil, "saved")
		eq(record and record.Lock, nil, "lock released on leave")
		serverA.close()

		local serverB = App.newServer(H, "session-B", {
			DataStoreService = {
				GetDataStore = function()
					return store
				end,
				GetRequestBudgetForRequestType = function()
					return 100
				end,
			},
		})
		local again = App.boot(H, serverB, 9901, "Ava", { World = true })
		task.wait(0.5)
		local after = again.DataService.Get(again.player)
		ok(after ~= nil, "loaded on server B")
		local differences = diff(before, after)
		eq(#differences, 0, "identical after rejoining:\n  " .. table.concat(differences, "\n  "))

		-- What the new client shows.
		eq(again.UI.Current(), "Menu")
		ok(again.gui.CYL_Overlay.Root:FindFirstChild("TutorialTip", true) == nil, "no tutorial again")
		ok(again.button(again.screen("Menu"), "Play as Ava") ~= nil, "Play as Ava")
		local coins = again.screen("Menu"):FindFirstChild("Coins", true)
		local coinsText = coins and tostring(coins.Text):gsub(",", "") or ""
		ok(coinsText:find(tostring(after.Coins), 1, true) ~= nil, ("the coins (%d): %s"):format(after.Coins, coinsText))
		local client = again.Data.Get()
		-- (Except what the server never sends: receipts and each life's RNG seed.)
		local expected = TU.DeepCopy(after)
		expected.ProcessedReceipts = nil
		for _, life in pairs(expected.Slots) do
			if type(life) == "table" then
				life.Seed = nil
			end
		end
		ok(client.ProcessedReceipts == nil, "receipts aren't sent to the client")
		local clientDiff = diff(expected, client)
		eq(#clientDiff, 0, "the client's copy matches the server's:\n  " .. table.concat(clientDiff, "\n  "))
		local Settings = again.controller("SettingsController")
		eq(Settings.Get("MusicVolume"), 0.3)
		eq(Settings.Get("ReduceAnimations"), true)
		eq(Settings.Get("Graphics"), "Low")
		ava = again

		-- The traded item is in My Items.
		again.click(again.button(again.screen("Menu"), "My Items"), 0.5)
		ok(again.UI.Current() ~= "Menu", "My Items opened")
		ok(H.find(again.gui.CYL_Main, function(d)
			return tostring(d.Name):find(lifeBefore.Gift, 1, true) ~= nil
		end) ~= nil, "the traded item is listed")
		again.UI.Back()
		task.wait(0.4)

		-- Carry on from the same decision.
		local lifeSaved = before.Slots[lifeBefore.Key]
		again.click(again.button(again.screen("Menu"), "Play as"), 0.8)
		eq(again.UI.Current(), "Game", "back in the life")
		if again.Decision.GetMode() == "Outcome" then
			again.continue()
		end
		local okScenario, scenario = App.remotes(serverB).invoke(again.player, "GetScenario")
		ok(okScenario and scenario, "a scenario")
		eq(again.life().ScenarioIndex, lifeSaved.ScenarioIndex, "the same point in the life")
		eq(again.life().Age, lifeSaved.Age, "the same age")
		again.decide()
		ok(#again.life().Decisions == #lifeSaved.Decisions + 1, "and the next decision counts")
		local good, errors = again.noErrors()
		ok(good, errors)
		serverB.close()
		eq(store:GetAsync("Player_9901").Lock, nil, "shutdown released the lock")
	end)
end
