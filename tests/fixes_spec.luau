--[[
	Phase 11: regression tests for the bugs found while testing and polishing.
	Each test drives the real client (bridged to a real server) the way a
	player would, and fails on the old behaviour. Called from tests/run.luau.
]]

local task = require("@lune/task")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section
	local Enum = H.Enum
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")

	local function newServer(jobId: string)
		local store = MockDataStore.new()
		local server = H.new({
			Quiet = true,
			JobId = jobId,
			DataStoreService = {
				GetDataStore = function()
					return store
				end,
				GetRequestBudgetForRequestType = function()
					return 100
				end,
			},
		})
		server.run("ServerScriptService.Server.Main")
		return server
	end

	local function bootClient(server, userId: number, name: string, options)
		options = options or {}
		local serverPlayer = server.addPlayer(userId, name)
		task.wait(0.05)
		local client = H.new({ Quiet = true, IsServer = false, Viewport = options.Viewport, Gamepad = options.Gamepad, Touch = options.Touch, SafeInsets = options.SafeInsets })
		client.makeLocalPlayer(userId, name)
		for _, other in ipairs(options.Others or {}) do
			client.addOtherPlayer(other.UserId, other.Name)
		end
		H.bridge(server, client, serverPlayer, options.Latency)
		client.run("StarterPlayerScripts.Client.Main")
		task.wait(1.3)
		local app = {
			server = server,
			client = client,
			player = serverPlayer,
			UI = client.require("StarterPlayerScripts.Client.Controllers.UIController"),
			Decision = client.require("StarterPlayerScripts.Client.Controllers.DecisionController"),
			DataService = server.require("ServerScriptService.Server.Services.DataService"),
			gui = client.game.Players.LocalPlayer.PlayerGui,
		}
		function app.screen(screenName: string)
			return app.gui.CYL_Main.Root:FindFirstChild(screenName)
		end
		function app.button(root, text: string)
			return H.find(root, function(d)
				local label = d:IsA("GuiButton") and d:FindFirstChild("Label")
				return label and type(label.Text) == "string" and label.Text:find(text, 1, true) ~= nil
			end)
		end
		function app.label(root, text: string)
			return H.find(root, function(d)
				return d.ClassName == "TextLabel" and type(d.Text) == "string" and d.Text:find(text, 1, true) ~= nil
			end)
		end
		function app.click(button, wait: number?)
			assert(button, "click: no such button")
			button.Activated:Fire()
			task.wait(wait or 0.1)
		end
		function app.data()
			return app.DataService.Get(serverPlayer)
		end
		function app.life()
			local d = app.data()
			return d.Slots[d.ActiveSlot]
		end
		function app.waitFor(predicate, timeout: number?)
			local deadline = os.clock() + (timeout or 4)
			while not predicate() and os.clock() < deadline do
				task.wait(0.03)
			end
			return predicate()
		end
		-- Starts a life by name, from the menu's Play (first life) or New Life.
		function app.startLife(lifeName: string, viaNewLife: boolean?)
			if viaNewLife then
				app.click(app.button(app.screen("Menu"), "New Life"), 0.3)
				app.click(app.button(app.screen("SlotSelect"), "Start New Life"), 0.3)
			else
				app.click(app.button(app.screen("Menu"), "Play"), 0.3)
			end
			local box = H.find(app.screen("NameEntry"), function(d)
				return d.ClassName == "TextBox"
			end)
			box.Text = lifeName
			app.click(app.button(app.screen("NameEntry"), "Start Life"), 0.8)
		end
		-- The first open card on the decision screen.
		function app.openCard()
			return H.find(app.screen("Game"), function(d)
				return d.ClassName == "TextButton" and d.Parent and d.Parent.Name == "Choices" and d.BackgroundTransparency < 0.4
			end)
		end
		function app.noErrors()
			local all = {}
			for _, e in ipairs(app.client.errors) do
				table.insert(all, "client: " .. e)
			end
			for _, e in ipairs(app.server.errors) do
				table.insert(all, "server: " .. e)
			end
			return #all == 0, table.concat(all, "\n")
		end
		return app
	end

	section("Phase 11 fixes: server")
	test("Triggering an unknown city event is refused instead of throwing", function()
		local server0 = newServer("fixes-city")
		local City = server0.require("ServerScriptService.Server.Services.CityEventService")
		local done, why = City.Trigger("CE_NoSuchEvent")
		eq(done, false)
		eq(why, "NoEvent")
		eq(City.Current(), nil, "nothing started")
		ok((City.Trigger("CE_Market")), "a real one still starts")
		eq(#server0.errors, 0, table.concat(server0.errors, "\n"))
		server0.close()
	end)

	test("Lifetime records update after city events and life actions, not only decisions", function()
		-- Phase 11 bug: the richest-life record, careers and homes ever held
		-- were only recorded when a decision was made.
		local server0 = newServer("fixes-lifetime")
		local player = server0.addPlayer(7301, "Saver")
		task.wait(0.05)
		local DS = server0.require("ServerScriptService.Server.Services.DataService")
		local LS = server0.require("ServerScriptService.Server.Services.LifeService")
		local City = server0.require("ServerScriptService.Server.Services.CityEventService")
		local NewLife = server0.require("ReplicatedStorage.Shared.Data.DataTemplate").NewLife
		DS.Update(player, function(d)
			local life = NewLife("Saver", 4242)
			life.Age, life.Stage = 30, 4
			life.Money = 50000
			life.Career = { Id = "Doctor", Level = 3, YearsInRole = 2 }
			d.Slots.Slot1 = life
			d.ActiveSlot = "Slot1"
		end)
		local function lifetime()
			return DS.Get(player).Lifetime
		end
		eq(lifetime().HighestNetWorth, 0, "nothing recorded yet")
		local started, event = City.Trigger("CE_Market")
		ok(started, "a city event starts")
		ok((City.Respond(player, event.EventId, true)), "Saver joins it")
		ok(lifetime().HighestNetWorth >= 49000, ("the city event recorded the net worth ($%d)"):format(lifetime().HighestNetWorth))
		eq(lifetime().CareersHeld.Doctor, true, "and the career")
		eq(lifetime().TopCareerLevel, 3, "and its level")
		DS.Update(player, function(d)
			d.Lifetime.HighestNetWorth = 0
			d.Slots.Slot1.Assets.Mansion = true
		end)
		ok((LS.SetFocus(player, "Career")), "a life action")
		ok(lifetime().HighestNetWorth > 0, "records the net worth too")
		eq(lifetime().AssetsOwned.Mansion, true, "and the homes owned")
		eq(#server0.errors, 0, table.concat(server0.errors, "\n"))
		server0.close()
	end)

	section("Phase 11 fixes: the decision loop")
	local server = newServer("fixes-decisions")
	local app = bootClient(server, 7101, "Fixer")
	app.DataService.Update(app.player, function(d)
		d.Tutorial.Completed = true
	end)
	task.wait(0.3)

	test("An outcome left unread stays with its own life", function()
		app.startLife("Alpha Life")
		eq(app.UI.Current(), "Game")
		local game = app.screen("Game")
		app.click(app.openCard(), 0.1)
		app.click(app.button(game:FindFirstChild("ConfirmBar", true), "Confirm"), 0.8)
		eq(app.Decision.GetMode(), "Outcome")
		local alphaSlot = app.data().ActiveSlot
		ok(app.label(game, "Alpha Life"), "Alpha's outcome is showing")
		-- Leave from the outcome card, then start a second life.
		app.click(game.HUD:FindFirstChild("Menu", true), 0.4)
		eq(app.UI.Current(), "Menu")
		app.startLife("Beta Life", true)
		eq(app.UI.Current(), "Game")
		ok(app.data().ActiveSlot ~= alphaSlot, "Beta is in another slot")
		eq(app.Decision.GetMode(), "Scenario", "Beta starts on its first decision, not Alpha's outcome")
		eq(app.label(game, "Alpha Life"), nil, "nothing of Alpha's shows in Beta's life")
		-- Back to Alpha: its unread outcome is still there to read.
		app.click(game.HUD:FindFirstChild("Menu", true), 0.4)
		app.click(app.button(app.screen("Menu"), "Continue"), 0.4)
		local slotButton = H.find(app.screen("SlotSelect"), function(d)
			return d:IsA("GuiButton") and d.Name == "Continue" and d:FindFirstAncestor(alphaSlot) ~= nil
		end)
		app.click(slotButton, 0.8)
		eq(app.UI.Current(), "Game")
		eq(app.life().Name, "Alpha Life")
		eq(app.Decision.GetMode(), "Outcome", "Alpha's own outcome comes back")
		ok(app.label(game, "Alpha Life"), "with Alpha's story")
		-- Continue past the outcome (and the life event that sometimes comes with it).
		ok(app.waitFor(function()
			local mode = app.Decision.GetMode()
			local continue = (mode == "Outcome" or mode == "Event") and app.button(game, "Continue")
			if continue then
				continue.Activated:Fire()
			end
			return app.Decision.GetMode() == "Scenario"
		end, 10), "and the loop carries on")
		local clean, report = app.noErrors()
		ok(clean, report)
	end)

	server.close()

	-- A fresh player, so this test doesn't depend on the one above.
	local server2 = newServer("fixes-enter")
	local typist = bootClient(server2, 7102, "Typist")
	typist.DataService.Update(typist.player, function(d)
		d.Tutorial.Completed = true
	end)
	task.wait(0.3)
	test("Pressing Enter again right after confirming doesn't skip the outcome", function()
		local app = typist
		app.startLife("Quick Fingers")
		local game = app.screen("Game")
		local before = #app.life().Decisions
		local uis = app.client.game:GetService("UserInputService")
		local Net = app.client.require("ReplicatedStorage.Shared.Net")
		local original = Net.Invoke
		local makeChoiceCalls = 0
		Net.Invoke = function(name, ...)
			if name == "MakeChoice" then
				makeChoiceCalls += 1
			end
			return original(name, ...)
		end
		H.cleanup(function()
			Net.Invoke = original
		end)
		app.click(app.openCard(), 0.05)
		app.button(game:FindFirstChild("ConfirmBar", true), "Confirm").Activated:Fire()
		-- An impatient player hammers Enter while the choice is being made.
		local started = os.clock()
		while os.clock() - started < 0.8 and app.Decision.GetMode() ~= "Outcome" do
			uis.InputBegan:Fire({ KeyCode = Enum.KeyCode.Return, UserInputType = Enum.UserInputType.Keyboard }, false)
			task.wait(0.03)
		end
		eq(app.Decision.GetMode(), "Outcome", "the outcome shows")
		task.wait(0.3)
		eq(app.Decision.GetMode(), "Outcome", "and stays until the player moves on")
		eq(makeChoiceCalls, 1, "the choice was sent once")
		eq(#app.life().Decisions, before + 1, "one decision recorded")
		local clean, report = app.noErrors()
		ok(clean, report)
	end)
	server2.close()

	section("Phase 11 fixes: a group decision doesn't cancel a trade")
	local server3 = newServer("fixes-trade")
	local ana = bootClient(server3, 7201, "Ana", { Others = { { UserId = 7202, Name = "Ben" }, { UserId = 7203, Name = "Cy" } } })
	local ben = bootClient(server3, 7202, "Ben", { Others = { { UserId = 7201, Name = "Ana" }, { UserId = 7203, Name = "Cy" } } })
	local cy = bootClient(server3, 7203, "Cy", { Others = { { UserId = 7201, Name = "Ana" }, { UserId = 7202, Name = "Ben" } } })
	for _, api in ipairs({ ana, ben, cy }) do
		api.DataService.Update(api.player, function(d)
			d.Tutorial.Completed = true
			d.Inventory.Owned.Pet_Cat = true
		end)
	end
	task.wait(0.3)
	local Trade = server3.require("ServerScriptService.Server.Services.TradeService")
	local Party = server3.require("ServerScriptService.Server.Services.PartyService")
	local function overlay(api)
		return api.gui.CYL_Overlay.Root
	end
	local function notified(api, text: string): boolean
		local Notifications = api.client.require("StarterPlayerScripts.Client.Controllers.NotificationController")
		for _, item in ipairs(Notifications.History()) do
			if (item.Text or ""):find(text, 1, true) or (item.Title or ""):find(text, 1, true) then
				return true
			end
		end
		return false
	end
	-- Ana trades with Cy (who isn't in her circle) from the Friends screen.
	local function anaTradesWithCy()
		ana.click(ana.screen("Game").HUD:FindFirstChild("Circle", true), 0.3)
		ana.click(ana.screen("Friends"):FindFirstChild("Trade7203", true), 0.4)
		cy.click(overlay(cy):FindFirstChild("AcceptTrade", true), 0.5)
		ok(overlay(ana):FindFirstChild("TradeModal"), "Ana's trade window is open")
		ana.click(overlay(ana).TradeModal:FindFirstChild("Item_Pet_Cat", true), 0.4)
		ok(Trade.SessionOf(ana.player), "the trade is live")
	end
	local function backToGame(api)
		if api.UI.Current() == "Friends" then
			api.click(api.screen("Friends").Header:FindFirstChild("Back", true), 0.3)
		end
		eq(api.UI.Current(), "Game")
	end
	local function benStartsGroupDecision()
		ben.click(ben.screen("Game").HUD:FindFirstChild("Circle", true), 0.3)
		ben.click(ben.screen("Friends"):FindFirstChild("StartGroupEvent", true), 0.5)
		ok(overlay(ben):FindFirstChild("GroupEventModal"), "Ben sees the vote")
	end

	test("A group vote that starts mid-trade waits until the trade window closes", function()
		ana.startLife("Ana Life")
		ben.startLife("Ben Life")
		ana.click(ana.screen("Game").HUD:FindFirstChild("Circle", true), 0.3)
		ana.click(ana.screen("Friends"):FindFirstChild("Invite7202", true), 0.4)
		ben.click(overlay(ben):FindFirstChild("AcceptInvite", true), 0.5)
		ok(Party.SameParty(ana.player, ben.player), "Ana and Ben share a Life Circle")
		backToGame(ana)
		backToGame(ben)

		anaTradesWithCy()
		benStartsGroupDecision()
		ok(overlay(ana):FindFirstChild("TradeModal"), "Ana's trade window stays open")
		eq(overlay(ana):FindFirstChild("GroupEventModal"), nil, "the vote doesn't replace it")
		ok(Trade.SessionOf(ana.player), "and the trade wasn't cancelled")
		ok(notified(ana, "The vote opens as soon as you're free"), "Ana is told the vote is waiting")
		-- Ana finishes with the trade; the vote is there to answer.
		ana.click(overlay(ana).TradeModal:FindFirstChild("CancelTrade", true), 0.5)
		eq(Trade.SessionOf(ana.player), nil, "Ana ended the trade herself")
		local vote = overlay(ana):FindFirstChild("GroupEventModal")
		ok(vote, "now Ana sees the vote")
		local card = vote and H.find(vote, function(d)
			return d.ClassName == "TextButton" and d.Name:sub(1, 4) == "Vote" and d.BackgroundTransparency < 0.4
		end)
		ok(card, "with choices to vote for")
		ana.click(card, 0.3)
		ben.click(overlay(ben).GroupEventModal:FindFirstChild(card.Name, true), 0.6)
		ok(ana.label(overlay(ana):FindFirstChild("GroupEventModal"), "The group chose"), "and the result")
		ana.click(overlay(ana).GroupEventModal:FindFirstChild("CloseGroupResult", true), 0.3)
		ben.click(overlay(ben).GroupEventModal:FindFirstChild("CloseGroupResult", true), 0.3)
		for _, api in ipairs({ ana, ben, cy }) do
			local clean, report = api.noErrors()
			ok(clean, report)
		end
	end)

	test("A group result that lands mid-trade shows once the other player ends the trade", function()
		local cooldown, seconds, requestCooldown = Party.EventCooldown, Party.VoteSeconds, Trade.RequestCooldown
		Party.EventCooldown, Party.VoteSeconds, Trade.RequestCooldown = 0, 1, 0
		H.cleanup(function()
			Party.EventCooldown, Party.VoteSeconds, Trade.RequestCooldown = cooldown, seconds, requestCooldown
		end)
		backToGame(ana)
		backToGame(ben)
		anaTradesWithCy()
		benStartsGroupDecision()
		-- Nobody else votes; time runs out while Ana is still trading.
		task.wait(1.5)
		ok(overlay(ana):FindFirstChild("TradeModal"), "Ana's trade window is still open")
		ok(Trade.SessionOf(ana.player), "and the trade is still live")
		ok(notified(ana, "Group decision made"), "Ana is told the group decided")
		eq(overlay(ana):FindFirstChild("GroupEventModal"), nil, "the result waits")
		-- Cy calls the trade off; Ana's window closes and the result appears.
		cy.click(overlay(cy).TradeModal:FindFirstChild("CancelTrade", true), 0.6)
		eq(overlay(ana):FindFirstChild("TradeModal"), nil, "Ana's trade window closed")
		local result = overlay(ana):FindFirstChild("GroupEventModal")
		ok(result and ana.label(result, "The group chose"), "the group's result shows")
		ana.click(result:FindFirstChild("CloseGroupResult", true), 0.3)
		local benResult = overlay(ben):FindFirstChild("CloseGroupResult", true)
		if benResult then
			ben.click(benResult, 0.3)
		end
		for _, api in ipairs({ ana, ben, cy }) do
			local clean, report = api.noErrors()
			ok(clean, report)
		end
	end)

	test("A group vote that starts during a Life Reveal waits for the reveal to end", function()
		local cooldown, revealCooldown = Party.EventCooldown, Party.RevealCooldown
		Party.EventCooldown, Party.RevealCooldown = 0, 0
		H.cleanup(function()
			Party.EventCooldown, Party.RevealCooldown = cooldown, revealCooldown
		end)
		local AnaReveal = ana.client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		ok((Party.StartReveal(ben.player)), "Ben starts a Group Life Reveal")
		task.wait(0.3)
		ok(AnaReveal.IsPlaying(), "Ana is watching it")
		ok((Party.StartEvent(ben.player)), "then a group decision")
		task.wait(0.3)
		eq(overlay(ana):FindFirstChild("GroupEventModal"), nil, "the vote doesn't open unseen under the reveal")
		ok(notified(ana, "The vote opens as soon as you're free"), "Ana is told it's waiting")
		-- Ana closes the reveal; the vote is right there.
		local revealGui = ana.gui:FindFirstChild("CYL_Reveal")
		ok(ana.waitFor(function()
			local close = revealGui:FindFirstChild("RevealGroupClose", true)
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			if close then
				close.Activated:Fire()
			elseif skip then
				skip.Activated:Fire()
			end
			return not AnaReveal.IsPlaying()
		end, 8), "Ana finished the reveal")
		task.wait(0.3)
		local vote = overlay(ana):FindFirstChild("GroupEventModal")
		ok(vote and H.find(vote, function(d)
			return d.ClassName == "TextButton" and d.Name:sub(1, 4) == "Vote"
		end), "and the vote opens for her")
		for _, api in ipairs({ ana, ben, cy }) do
			local clean, report = api.noErrors()
			ok(clean, report)
		end
	end)
	server3.close()

	section("Phase 11 fixes: quick taps in a trade")
	test("Two quick taps in the trade window offer both items, even with network lag", function()
		-- Phase 11 bug: each tap rebuilt the offer from the last one the server
		-- confirmed, so a second tap before the reply replaced the first item.
		local server7 = newServer("fixes-quicktrade")
		local dee = bootClient(server7, 7701, "Dee", { Latency = 0.3, Others = { { UserId = 7702, Name = "Eli" } } })
		local eli = bootClient(server7, 7702, "Eli", { Latency = 0.3, Others = { { UserId = 7701, Name = "Dee" } } })
		for _, api in ipairs({ dee, eli }) do
			api.DataService.Update(api.player, function(d)
				d.Tutorial.Completed = true
				if api == dee then -- (you can't be offered something you already own)
					d.Inventory.Owned.Pet_Cat = true
					d.Inventory.Owned.Acc_Cap = true
				end
			end)
		end
		task.wait(0.6)
		local Trade = server7.require("ServerScriptService.Server.Services.TradeService")
		dee.UI.Show("Friends")
		task.wait(0.5)
		dee.click(dee.screen("Friends"):FindFirstChild("Trade7702", true), 0.8)
		eli.click(eli.gui.CYL_Overlay.Root:FindFirstChild("AcceptTrade", true), 1)
		local window = dee.gui.CYL_Overlay.Root:FindFirstChild("TradeModal")
		ok(window, "Dee's trade window is open")
		local cat, cap = window:FindFirstChild("Item_Pet_Cat", true), window:FindFirstChild("Item_Acc_Cap", true)
		ok(cat and cap, "with both items to offer")
		cat.Activated:Fire()
		cap.Activated:Fire() -- before the first reply is back
		ok(dee.waitFor(function()
			local session = Trade.SessionOf(dee.player)
			return session ~= nil and #session.Offers[dee.player] == 2
		end, 4), "both items are offered")
		local session = Trade.SessionOf(dee.player)
		local offered = session and table.concat(session.Offers[dee.player], ",") or "no trade"
		ok(offered:find("Pet_Cat", 1, true) and offered:find("Acc_Cap", 1, true), "offered: " .. offered)
		-- And a quick undo leaves just the cat.
		cap = dee.gui.CYL_Overlay.Root.TradeModal:FindFirstChild("Item_Acc_Cap", true)
		cap.Activated:Fire()
		task.wait(0.05)
		local catAgain = dee.gui.CYL_Overlay.Root.TradeModal:FindFirstChild("Item_Pet_Cat", true)
		catAgain.Activated:Fire()
		catAgain.Activated:Fire()
		task.wait(2)
		session = Trade.SessionOf(dee.player)
		offered = session and table.concat(session.Offers[dee.player], ",") or "no trade"
		eq(offered, "Pet_Cat", "taps that undo each other end where they should")
		local clean, report = dee.noErrors()
		ok(clean, report)
		server7.close()
	end)

	section("Phase 11 fixes: Lifeville walkers")
	test("Walkers on long paths keep walking past Roblox's 8-second MoveTo limit instead of jumping ahead", function()
		-- Phase 11 bug: Roblox ends a MoveTo after 8 s; every leg longer than
		-- that ended with the walker hopping to the next corner. Time runs ten
		-- times faster here: MoveTo gives up after 0.8 s, walkers re-issue it
		-- every 0.6 s (in the game, 8 s and 6 s).
		H.MoveToTimeout = 0.8
		H.cleanup(function()
			H.MoveToTimeout = 8
		end)
		local store = MockDataStore.new()
		local server9 = H.new({ Quiet = true, JobId = "fixes-walkers", DataStoreService = { GetDataStore = function()
			return store
		end, GetRequestBudgetForRequestType = function()
			return 100
		end } })
		local NPCService = server9.require("ServerScriptService.Server.Services.NPCService")
		NPCService.MoveRefresh = 0.6
		server9.run("ServerScriptService.Server.Main")
		local World = server9.require("ReplicatedStorage.Shared.Data.World")
		local loop = World.WalkLoops[1]
		local a, b = loop.Points[1], loop.Points[2]
		local leg = math.abs(b[1] - a[1]) + math.abs(b[2] - a[2])
		ok(leg > loop.Speed * 8, ("a leg (%d studs at %d studs/s) takes longer than 8 s"):format(leg, loop.Speed))
		task.wait(0.5)
		local last = NPCService.PositionOf(loop.Walker)
		ok(last, "the walker is out")
		local longest, travelled = 0, 0
		for _ = 1, 40 do
			task.wait(0.1)
			local now = NPCService.PositionOf(loop.Walker)
			local step = math.sqrt((now.X - last.X) ^ 2 + (now.Z - last.Z) ^ 2)
			longest = math.max(longest, step)
			travelled += step
			last = now
		end
		ok(travelled > loop.Speed * 2, ("it kept walking (%.0f studs in 4 s)"):format(travelled))
		ok(longest < loop.Speed * 0.35, ("never jumping ahead: the biggest step in 0.1 s was %.1f studs"):format(longest))
		eq(#server9.errors, 0, table.concat(server9.errors, "\n"))
		server9.close()
	end)

	section("Phase 11 fixes: tutorial")
	test("Replaying the tutorial shows the first tip even when the server is slow to reply", function()
		-- Phase 11 bug: the first tip was shown after a fixed 0.5 s, before the
		-- reset had arrived, so on a slow connection nothing appeared.
		local server8 = newServer("fixes-tutorial")
		local slow = bootClient(server8, 7801, "Slow", { Latency = 0.8 })
		local NewLife = server8.require("ReplicatedStorage.Shared.Data.DataTemplate").NewLife
		slow.DataService.Update(slow.player, function(d)
			d.Tutorial.Completed = true
			d.Tutorial.Step = 6
			d.Slots.Slot1 = NewLife("Slowpoke", 99) -- a life on the go: the menu doesn't offer tip 1 itself
			d.ActiveSlot = "Slot1"
		end)
		task.wait(1)
		slow.UI.Show("Help")
		task.wait(0.4)
		slow.click(slow.button(slow.screen("Help"), "Replay the tutorial"), 0.1)
		ok(slow.waitFor(function()
			for _, child in ipairs(slow.gui.CYL_Overlay.Root:GetChildren()) do
				local count = child.Name == "TutorialTip" and child.Visible ~= false and child:FindFirstChild("Count")
				if count and count.Text:find("Tip 1 of", 1, true) then
					return true
				end
			end
			return false
		end, 5), "the first tip shows")
		eq(slow.data().Tutorial.Completed, false, "the tutorial is on again")
		local clean, report = slow.noErrors()
		ok(clean, report)
		server8.close()
	end)

	section("Phase 11 fixes: settings")
	local server4 = newServer("fixes-settings")
	local desk = bootClient(server4, 7401, "Desk")
	local phone = bootClient(server4, 7402, "Phone", { Touch = true })
	test("Camera sensitivity changes how far the mouse turns the camera", function()
		-- Phase 11 bug: the slider saved a value that nothing used.
		desk.click(desk.button(desk.screen("Menu"), "Settings"), 0.3)
		local row = desk.screen("Settings"):FindFirstChild("Camera sensitivity (mouse)", true)
		ok(row, "the slider is there on a computer")
		local uis = desk.client.game:GetService("UserInputService")
		eq(uis.MouseDeltaSensitivity, 1, "normal speed to start")
		desk.click(desk.button(row, "+"), 0.1)
		ok(math.abs(uis.MouseDeltaSensitivity - 1.1) < 1e-6, ("one step faster (%s)"):format(tostring(uis.MouseDeltaSensitivity)))
		task.wait(1.2)
		ok(math.abs(desk.data().Settings.CameraSensitivity - 1.1) < 1e-6, "and saved")
		phone.click(phone.button(phone.screen("Menu"), "Settings"), 0.3)
		eq(phone.UI.Current(), "Settings")
		eq(phone.screen("Settings"):FindFirstChild("Camera sensitivity (mouse)", true), nil, "no mouse, no slider (Roblox's own menu sets touch camera speed)")
		for _, api in ipairs({ desk, phone }) do
			local clean, report = api.noErrors()
			ok(clean, report)
		end
	end)

	test("Sliders don't leave input handlers behind; dragging still works", function()
		-- Phase 11 bug: every slider connected to UserInputService for good,
		-- so each visit to Settings added more handlers.
		local uis = desk.client.game:GetService("UserInputService")
		local settingsScreen = desk.screen("Settings")
		local function visit()
			desk.UI.Back()
			task.wait(0.2)
			desk.click(desk.button(desk.screen("Menu"), "Settings"), 0.3)
		end
		visit()
		local changedBefore = uis.InputChanged:_handlerCount()
		local before = changedBefore + uis.InputEnded:_handlerCount()
		for _ = 1, 5 do
			visit()
		end
		eq(uis.InputChanged:_handlerCount() + uis.InputEnded:_handlerCount(), before, "same number of input handlers after 5 more visits")
		-- Drag the music slider's track: it follows the mouse, then lets go.
		local row = settingsScreen:FindFirstChild("Music volume", true)
		local track = row:FindFirstChild("Track", true)
		local Settings = desk.client.require("StarterPlayerScripts.Client.Controllers.SettingsController")
		-- The harness doesn't lay out frames, so give the track the on-screen
		-- rectangle Roblox would.
		local V2 = H.Datatypes.Vector2.new
		local x0, width = 300, 400
		track.AbsolutePosition, track.AbsoluteSize = V2(x0, 200), V2(width, 48)
		track.InputBegan:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = V2(x0 + width * 0.2, 0) })
		task.wait(0.05)
		eq(uis.InputChanged:_handlerCount(), changedBefore + 1, "following the mouse during the drag")
		uis.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = V2(x0 + width * 0.9, 0) })
		task.wait(0.05)
		ok(math.abs(Settings.Get("MusicVolume") - 0.9) < 0.051, ("dragged to about 90%% (%s)"):format(tostring(Settings.Get("MusicVolume"))))
		uis.InputEnded:Fire({ UserInputType = Enum.UserInputType.MouseButton1, Position = V2(x0 + width * 0.9, 0) })
		task.wait(0.05)
		eq(uis.InputChanged:_handlerCount() + uis.InputEnded:_handlerCount(), before, "and lets go when the button is released")
		uis.InputChanged:Fire({ UserInputType = Enum.UserInputType.MouseMovement, Position = V2(x0, 0) })
		task.wait(0.05)
		ok(math.abs(Settings.Get("MusicVolume") - 0.9) < 0.051, "moving afterwards changes nothing")
		local clean, report = desk.noErrors()
		ok(clean, report)
	end)

	test("Reduce animations stops the menu's moving background, and turning it off starts it again", function()
		-- Phase 11 bug: the backdrop loops start before saved settings load
		-- and never stopped.
		local Anim = desk.client.require("StarterPlayerScripts.Client.UILib.Anim")
		ok(Anim.ActiveLoops() > 0, ("the backdrop drifts (%d loops)"):format(Anim.ActiveLoops()))
		local toggle = desk.screen("Settings"):FindFirstChild("Reduce animations", true)
		desk.click(toggle.Switch, 0.1)
		eq(Anim.Reduced, true)
		eq(Anim.ActiveLoops(), 0, "everything holds still")
		desk.click(desk.screen("Settings"):FindFirstChild("Reduce animations", true).Switch, 0.1)
		eq(Anim.Reduced, false)
		ok(Anim.ActiveLoops() > 0, "and moves again")
		local clean, report = desk.noErrors()
		ok(clean, report)
	end)
	server4.close()

	section("Phase 11 fixes: gamepad")
	local server5 = newServer("fixes-gamepad")
	local pad = bootClient(server5, 7501, "Pad", { Gamepad = true })
	pad.DataService.Update(pad.player, function(d)
		d.Tutorial.Completed = true
		d.Coins = 5000
	end)
	task.wait(0.3)
	test("Gamepad B on a \"Buy this?\" question answers No and keeps the item panel open", function()
		-- Phase 11 bug: the panel's B handler went first, closed the item
		-- panel and left the question floating over the shop.
		local CAS = pad.client.game:GetService("ContextActionService")
		local overlay = pad.gui.CYL_Overlay.Root
		pad.click(pad.button(pad.screen("Menu"), "Shop"), 0.4)
		pad.click(pad.screen("Shop"):FindFirstChild("Item_Acc_Cap", true), 0.3)
		ok(overlay:FindFirstChild("ItemModal"), "the item panel is open")
		pad.click(overlay.ItemModal:FindFirstChild("Buy", true), 0.3)
		ok(overlay:FindFirstChild("ConfirmModal"), "it asks before buying")
		CAS.Bound.CYL_ClosePanel("CYL_ClosePanel", Enum.UserInputState.Begin)
		task.wait(0.5)
		eq(overlay:FindFirstChild("ConfirmModal"), nil, "B answered the question")
		ok(overlay:FindFirstChild("ItemModal"), "and the item panel is still there")
		eq(pad.data().Inventory.Owned.Acc_Cap, nil, "nothing was bought")
		eq(pad.data().Coins, 5000, "no coins spent")
		CAS.Bound.CYL_ClosePanel("CYL_ClosePanel", Enum.UserInputState.Begin)
		task.wait(0.4)
		eq(overlay:FindFirstChild("ItemModal"), nil, "a second B closes the panel")
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	-- What A would press: a control that's on screen (everything up to its
	-- ScreenGui visible), or nil.
	local GuiService = pad.client.game:GetService("GuiService")
	local CAS = pad.client.game:GetService("ContextActionService")
	local function showing(obj): boolean
		local node = obj
		while node do
			if node.ClassName == "ScreenGui" then
				return node.Enabled ~= false and node.Parent ~= nil
			elseif node.Visible == false then
				return false
			end
			node = node.Parent
		end
		return false
	end
	local function selection()
		local selected = GuiService.SelectedObject
		return if selected and showing(selected) then selected else nil
	end
	local function describe(obj)
		return if obj then obj:GetFullName() else "nothing"
	end
	local function press(action: string)
		CAS.Bound[action](action, Enum.UserInputState.Begin)
	end

	test("With a gamepad, every screen that opens has one of its own controls selected", function()
		-- Phase 11 bug: only the menu and settings chose a control; elsewhere
		-- the selection stayed on the last screen's hidden button.
		pad.UI.Show("Menu")
		task.wait(0.4)
		for _, name in ipairs({ "Shop", "Inventory", "Achievements", "Leaderboards", "Friends", "LifeHistory", "Help", "Settings", "Credits" }) do
			pad.UI.Show(name)
			task.wait(0.4)
			local selected = selection()
			ok(selected and selected:IsDescendantOf(pad.screen(name)), name .. ": selected " .. describe(GuiService.SelectedObject))
			press("CYL_Back")
			task.wait(0.4)
			eq(pad.UI.Current(), "Menu", name .. ": B goes back")
			selected = selection()
			ok(selected and selected:IsDescendantOf(pad.screen("Menu")), name .. ": back on the menu, selected " .. describe(GuiService.SelectedObject))
		end
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	test("A rebuilt screen keeps the gamepad selection on the same control", function()
		-- Phase 11 bug: a shop tab rebuilds the whole screen, destroying the
		-- selected tab; the selection pointed at nothing.
		pad.UI.Show("Shop")
		task.wait(0.4)
		local tab = pad.screen("Shop"):FindFirstChild("Tab_Hairstyles", true)
		ok(tab, "the Hairstyles tab")
		pad.UI.Focus(tab)
		eq(GuiService.SelectedObject, tab)
		pad.click(tab, 0.1)
		eq(tab.Parent, nil, "the click rebuilt the shop")
		pad.UI._keepSelection()
		local selected = selection()
		ok(selected and selected.Name == "Tab_Hairstyles" and selected ~= tab, "the new Hairstyles tab is selected: " .. describe(GuiService.SelectedObject))
		press("CYL_Back")
		task.wait(0.4)
	end)

	test("Closing a panel gives the gamepad selection back to the button that opened it", function()
		-- Phase 11 bug: the selection stayed on the closed panel's ✕.
		pad.startLife("Padlife")
		eq(pad.UI.Current(), "Game")
		ok(pad.waitFor(function()
			return pad.openCard() ~= nil
		end), "a decision")
		local people = pad.screen("Game"):FindFirstChild("People", true)
		ok(people, "the People button")
		pad.UI.Focus(people)
		pad.click(people, 0.4)
		local panel = pad.UI.CurrentPanel()
		ok(panel, "People opened")
		local selected = selection()
		ok(selected and panel and selected:IsDescendantOf(panel.Root), "the panel has the selection: " .. describe(GuiService.SelectedObject))
		press("CYL_ClosePanel")
		task.wait(0.4)
		pad.UI._keepSelection()
		selected = selection()
		ok(selected and selected.Name == "People" and selected:IsDescendantOf(pad.screen("Game")), "back on People: " .. describe(GuiService.SelectedObject))
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	test("During a Life Reveal the gamepad selection is on Skip, never on a hidden choice", function()
		-- Phase 11 bug: the selection stayed on a choice under the reveal, so
		-- pressing A during a group reveal could make that choice unseen.
		local card = pad.openCard()
		pad.UI.Focus(card)
		eq(GuiService.SelectedObject, card, "a choice is selected")
		local Reveal = pad.client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		task.spawn(Reveal.PlayGroup, { SessionId = 2, StartedBy = "Test", Cards = {}, Superlatives = {} })
		task.wait(0.4)
		ok(Reveal.IsPlaying(), "a reveal is playing")
		local revealGui = pad.gui:FindFirstChild("CYL_Reveal")
		local selected = selection()
		ok(selected and selected:IsDescendantOf(revealGui) and selected.Name == "RevealSkip", "Skip is selected: " .. describe(GuiService.SelectedObject))
		pad.UI.Focus(card) -- the game re-focusing its cards underneath...
		pad.UI._keepSelection()
		ok(selection() and selection():IsDescendantOf(revealGui), "...doesn't take the selection off the reveal")
		ok(pad.waitFor(function()
			local close = revealGui:FindFirstChild("RevealGroupClose", true)
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			local button = close or skip
			if button then
				ok(selection() and selection():IsDescendantOf(revealGui), "the selection stays on the reveal")
				button.Activated:Fire()
			end
			return not Reveal.IsPlaying()
		end, 8), "the reveal closes")
		task.wait(0.2)
		pad.UI._keepSelection()
		selected = selection()
		ok(selected and selected:IsDescendantOf(pad.screen("Game")) and selected.Parent and selected.Parent.Name == "Choices", "back on the choices: " .. describe(GuiService.SelectedObject))
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	test("A city event card doesn't take the selection; Y goes to it and back", function()
		-- Phase 11 bug: prompt cards were out of a gamepad's reach.
		local card = pad.openCard()
		pad.UI.Focus(card)
		local City = server5.require("ServerScriptService.Server.Services.CityEventService")
		ok((City.Trigger("CE_Festival")), "a city event")
		task.wait(0.4)
		local prompt = pad.gui.CYL_Overlay.Root.Prompts:FindFirstChildOfClass("CanvasGroup")
		ok(prompt, "its card shows")
		eq(GuiService.SelectedObject, card, "the choice keeps the selection")
		ok(prompt and prompt:FindFirstChild("Timer", true).Text:find("Y to answer", 1, true), "the card says how to answer")
		press("CYL_AnswerPrompt")
		local selected = selection()
		ok(selected and selected.Name == "CityJoin" and prompt and selected:IsDescendantOf(prompt), "Y selects Join: " .. describe(GuiService.SelectedObject))
		pad.click(prompt:FindFirstChild("CitySkip", true), 0.5)
		eq(GuiService.SelectedObject, card, "after answering, back on the choice")
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	test("Exploring with a gamepad: nothing selected so the thumbstick walks, and B goes back", function()
		pad.click(pad.screen("Game"):FindFirstChild("Explore", true), 0.5)
		eq(pad.UI.Current(), "Explore")
		pad.UI._keepSelection()
		eq(GuiService.SelectedObject, nil, "nothing selected")
		local map = pad.screen("Explore"):FindFirstChild("Map", true)
		pad.UI.Focus(map) -- the player moved to the top bar
		pad.click(map, 0.4)
		ok(pad.UI.CurrentPanel(), "the map is open")
		press("CYL_ClosePanel")
		task.wait(0.4)
		eq(GuiService.SelectedObject, map, "closing the map goes back to its button")
		GuiService.SelectedObject = nil -- the player went back to walking
		press("CYL_Back")
		task.wait(0.5)
		eq(pad.UI.Current(), "Game", "B leaves Lifeville")
		pad.UI._keepSelection()
		local selected = selection()
		ok(selected and selected:IsDescendantOf(pad.screen("Game")), "with a control selected: " .. describe(GuiService.SelectedObject))
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)

	test("A stage reveal that comes during a Group Life Reveal plays after it instead of being lost", function()
		-- Phase 11 bug: PlayStage returned straight away if another reveal was showing.
		local Reveal = pad.client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		local RevealLib = server5.require("ServerScriptService.Server.Lib.Reveal")
		local TableUtil = server5.require("ReplicatedStorage.Shared.Util.TableUtil")
		local payload = RevealLib.Stage(TableUtil.DeepCopy(pad.life()), 1, H.Random.new(5))
		payload.Twist = nil
		local revealGui = pad.gui:FindFirstChild("CYL_Reveal")
		task.spawn(Reveal.PlayGroup, { SessionId = 3, StartedBy = "Test", Cards = {}, Superlatives = {} })
		task.wait(0.3)
		ok(Reveal.IsPlaying(), "a group reveal is playing")
		local stageDone = false
		task.spawn(function()
			Reveal.PlayStage(payload)
			stageDone = true
		end)
		task.wait(0.3)
		ok(not stageDone, "the stage reveal waits its turn")
		ok(pad.waitFor(function()
			local close = revealGui:FindFirstChild("RevealGroupClose", true)
			if close then
				close.Activated:Fire()
				return true
			end
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			if skip then
				skip.Activated:Fire()
			end
			return false
		end, 8), "the group reveal ends")
		ok(pad.waitFor(function()
			return Reveal.IsPlaying() and H.find(revealGui, function(d)
				return d.ClassName == "TextLabel" and d.Text == "🔮  LIFE REVEAL"
			end) ~= nil
		end, 4), "then the stage reveal plays")
		ok(pad.waitFor(function()
			local continue = revealGui:FindFirstChild("RevealContinue", true)
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			if continue then
				continue.Activated:Fire()
			elseif skip then
				skip.Activated:Fire()
			end
			return stageDone
		end, 10), "and finishes")
		local clean, report = pad.noErrors()
		ok(clean, report)
	end)
	server5.close()

	section("Phase 11 fixes: phone layouts")
	local GL = require("./gui_layout")
	local V2 = H.Datatypes.Vector2.new
	local server6 = newServer("fixes-cards")
	-- A phone on its side: three narrow cards beside the confirm panel.
	local wide = bootClient(server6, 7601, "Wide", { Touch = true, Viewport = V2(844, 390) })
	wide.DataService.Update(wide.player, function(d)
		d.Tutorial.Completed = true
	end)
	task.wait(0.3)
	test("Long choices fit inside their cards when the cards sit side by side", function()
		-- Phase 11 bug: grid cells had a fixed height, so long choices
		-- spilled out of the bottom of their card.
		wide.startLife("Wordy")
		local Scenarios = server6.require("ServerScriptService.Server.Content.Scenarios")
		local ranked = {}
		for _, sc in ipairs(Scenarios.All) do
			local longest = 0
			for _, c in ipairs(sc.Choices) do
				longest = math.max(longest, #(c.Text or "") + #(c.Description or ""))
			end
			table.insert(ranked, { Id = sc.Id, Length = longest })
		end
		table.sort(ranked, function(a, b)
			return a.Length > b.Length
		end)
		local screen = { X = 0, Y = 0, W = 844, H = 390 }
		local problems, checked, tallest = {}, 0, 0
		for i = 1, 10 do
			local id = ranked[i].Id
			wide.DataService.Update(wide.player, function(d)
				d.Slots[d.ActiveSlot].CurrentScenario = id
			end)
			wide.Decision.Next()
			task.wait(0.5)
			for _ = 1, 3 do -- layout passes, as Roblox runs them
				GL.publish(GL.compute(wide.gui, screen), V2)
				task.wait(0.05)
			end
			local L = GL.compute(wide.gui, screen)
			local choices = wide.screen("Game"):FindFirstChild("Choices", true)
			ok(choices and choices:FindFirstChildOfClass("UIGridLayout"), id .. " shows its cards side by side")
			for _, card in ipairs(choices:GetChildren()) do
				local cr = L.rects[card]
				if cr and card.ClassName == "TextButton" then
					checked += 1
					tallest = math.max(tallest, cr.H)
					for _, d in ipairs(card:GetDescendants()) do
						local r = L.rects[d]
						if r and d.ClassName == "TextLabel" and r.Y + r.H > cr.Y + cr.H + 1 then
							table.insert(problems, ("%s/%s: %s ends %d px below the card"):format(id, card.Name, d.Name, math.floor(r.Y + r.H - cr.Y - cr.H)))
						end
					end
				end
			end
		end
		print(("    (checked %d cards; tallest %d px)"):format(checked, tallest))
		ok(checked >= 25, ("checked %d cards"):format(checked))
		eq(#problems, 0, table.concat(problems, "\n"))
		local clean, report = wide.noErrors()
		ok(clean, report)
	end)

	test("City event and invite buttons fit inside their card on a phone", function()
		-- Phase 11 bug: Join and Skip were 220 px each, wider together than
		-- the card, so Skip was cut off.
		local City = server6.require("ServerScriptService.Server.Services.CityEventService")
		ok((City.Trigger("CE_Festival")), "a city event")
		task.wait(0.4)
		local screen = { X = 0, Y = 0, W = 844, H = 390 }
		local L = GL.compute(wide.gui, screen)
		local overlay = wide.gui.CYL_Overlay.Root
		local card = overlay:FindFirstChild("Prompts", true) and overlay.Prompts:FindFirstChildOfClass("CanvasGroup")
		ok(card, "the event card is showing")
		local cr = card and L.rects[card]
		for _, name in ipairs({ "CityJoin", "CitySkip" }) do
			local button = card and card:FindFirstChild(name, true)
			local r = button and L.rects[button]
			ok(r, name .. " is there")
			if r and cr then
				ok(r.X >= cr.X - 1 and r.X + r.W <= cr.X + cr.W + 1, ("%s is inside the card (x %d–%d, card %d–%d)"):format(name, r.X, r.X + r.W, cr.X, cr.X + cr.W))
				ok(r.H >= 40, ("%s is big enough to tap (%d pt)"):format(name, r.H))
			end
		end
		wide.click(card:FindFirstChild("CitySkip", true), 0.4)
		local clean, report = wide.noErrors()
		ok(clean, report)
	end)

	test("The Life Reveal's Skip button stays clear of the notch and Roblox's buttons", function()
		-- Phase 11 bug: the reveal fills the whole screen and Skip sat in the
		-- top-right corner, under the notch on phones held sideways.
		local notched = bootClient(server6, 7602, "Notch", { Touch = true, Viewport = V2(844, 390), SafeInsets = { Top = 0, DeviceTop = 0, Left = 47, Right = 47, Bottom = 21 } })
		local Reveal = notched.client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		task.spawn(Reveal.PlayGroup, { SessionId = 1, StartedBy = "Test", Cards = {}, Superlatives = {} })
		task.wait(0.4)
		ok(Reveal.IsPlaying(), "a reveal is playing")
		local revealGui = notched.gui:FindFirstChild("CYL_Reveal")
		local skip = revealGui:FindFirstChild("RevealSkip", true)
		ok(skip, "with a Skip button")
		local L = GL.compute(notched.gui, { X = 0, Y = 0, W = 844, H = 390 })
		local r = skip and L.rects[skip]
		ok(r and r.X + r.W <= 844 - 47, ("Skip ends at x %s, left of the notch at %d"):format(tostring(r and r.X + r.W), 844 - 47))
		ok(r and r.H >= 40, "and is big enough to tap")
		ok(notched.waitFor(function()
			local close = revealGui:FindFirstChild("RevealGroupClose", true)
			local again = revealGui:FindFirstChild("RevealSkip", true)
			if close then
				close.Activated:Fire()
			elseif again then
				again.Activated:Fire()
			end
			return not Reveal.IsPlaying()
		end, 8), "the reveal closes")
		local clean, report = notched.noErrors()
		ok(clean, report)
	end)

	test("A small phone with a bigger UI scale still fits every HUD button", function()
		-- Phase 11 bug: at UI scale 1.25 a 375-wide phone was 352 virtual px
		-- wide and the row of HUD buttons (372 px) ran off the edge.
		local small = bootClient(server6, 7603, "Small", { Touch = true, Viewport = V2(375, 589) })
		small.DataService.Update(small.player, function(d)
			d.Tutorial.Completed = true
		end)
		local Settings = small.client.require("StarterPlayerScripts.Client.Controllers.SettingsController")
		Settings.Set("UIScale", 1.25)
		ok(small.waitFor(function()
			return small.UI.GetScale() > 0.86
		end, 3), ("the bigger setting still enlarges (scale %.2f)"):format(small.UI.GetScale()))
		task.wait(0.5)
		ok(small.UI.GetScale() > 0.86, ("and stays that way once the saved settings arrive (scale %.2f)"):format(small.UI.GetScale()))
		ok(small.UI.GetVirtualSize().X >= 400, ("but the screen stays at least 400 wide (%d)"):format(small.UI.GetVirtualSize().X))
		small.startLife("Tiny")
		eq(small.UI.Current(), "Game")
		local screen = { X = 0, Y = 0, W = 375, H = 589 }
		local L = GL.compute(small.gui, screen)
		local hud = small.screen("Game").HUD
		local hr = L.rects[hud]
		local problems = {}
		for _, d in ipairs(hud:GetDescendants()) do
			local r = L.rects[d]
			if r and (d.ClassName == "TextButton" or (d.Parent and d.Parent.Name == "Bottom")) then
				if r.X < hr.X - 1 or r.X + r.W > hr.X + hr.W + 1 then
					table.insert(problems, ("%s runs off the HUD (x %d–%d, HUD %d–%d)"):format(d.Name, r.X, r.X + r.W, hr.X, hr.X + hr.W))
				end
				if d.ClassName == "TextButton" and (r.W < 39.5 or r.H < 39.5) then
					table.insert(problems, ("%s is too small to tap (%dx%d pt)"):format(d.Name, r.W, r.H))
				end
			end
		end
		eq(#problems, 0, table.concat(problems, "\n"))
		local clean, report = small.noErrors()
		ok(clean, report)
	end)

	test("A phone held upright still shows what you do (school, job or retired) in the HUD", function()
		-- Phase 11 bug: below 760 px the occupation chip was simply left out.
		local upright = bootClient(server6, 7608, "Upright", { Touch = true, Viewport = V2(390, 844) })
		upright.DataService.Update(upright.player, function(d)
			d.Tutorial.Completed = true
		end)
		task.wait(0.3)
		upright.startLife("Tall")
		eq(upright.UI.Current(), "Game")
		local hud = upright.screen("Game").HUD
		local occupation = hud:FindFirstChild("Occupation", true)
		local label = occupation and occupation:FindFirstChild("Label")
		ok(label and label.Text:find("Pupil", 1, true), "it says: " .. tostring(label and label.Text))
		local L = GL.compute(upright.gui, { X = 0, Y = 0, W = 390, H = 844 })
		local r, hr = label and L.rects[label], L.rects[hud]
		ok(r and hr and r.Y >= hr.Y and r.Y + r.H <= hr.Y + hr.H + 0.5 and r.X >= hr.X and r.X + r.W <= hr.X + hr.W + 0.5, "inside the HUD")
		local content = upright.screen("Game"):FindFirstChild("Content")
		local cr = content and L.rects[content]
		ok(cr and r and cr.Y >= r.Y + r.H - 0.5, "and the decision area starts below it")
		local clean, report = upright.noErrors()
		ok(clean, report)
	end)

	test("The final Life Reveal shows how happy the life was, not only the money", function()
		-- Phase 11 gap: the end of a life showed net worth and career but never
		-- happiness, which the game is about as much as money.
		local viewer = bootClient(server6, 7609, "Viewer", { Touch = true, Viewport = V2(844, 390) })
		viewer.DataService.Update(viewer.player, function(d)
			d.Tutorial.Completed = true
		end)
		task.wait(0.3)
		viewer.startLife("Joy")
		local entry = server6.require("ServerScriptService.Server.Lib.Reveal").Final(viewer.life(), 1)
		entry.Stats.Happiness = 72
		local Reveal = viewer.client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		local result = nil
		task.spawn(function()
			result = Reveal.PlayFinal(entry)
		end)
		local revealGui = viewer.gui:FindFirstChild("CYL_Reveal")
		-- Tap through the earlier steps (a tap speeds up the current one).
		local found = viewer.waitFor(function()
			if revealGui:FindFirstChild("RevealHappiness", true) then
				return true
			end
			local tap = revealGui:FindFirstChild("Tap", true)
			if tap then
				tap.Activated:Fire()
			end
			return false
		end, 20)
		ok(found, "a happiness step comes up")
		task.wait(1.3) -- the number counts up
		local score = revealGui:FindFirstChild("RevealHappiness", true)
		ok(score and score.Text == "🙂 72", "it shows the life's happiness: " .. tostring(score and score.Text))
		local stage = score and score.Parent
		ok(stage and viewer.label(stage, "How happy you were"), "with a title")
		ok(stage and viewer.label(stage, "A happy life"), "and a verdict that fits the number")
		ok(stage and viewer.label(stage, "Life score " .. entry.Overall), "and the overall life score")
		local L = GL.compute(viewer.gui, { X = 0, Y = 0, W = 844, H = 390 })
		local offScreen = {}
		for _, d in ipairs(stage and stage:GetDescendants() or {}) do
			local r = d.ClassName == "TextLabel" and L.rects[d]
			if r and (r.X < 0 or r.Y < 0 or r.X + r.W > 844.5 or r.Y + r.H > 390.5) then
				table.insert(offScreen, ("%q at %d,%d %dx%d"):format(d.Text, r.X, r.Y, r.W, r.H))
			end
		end
		eq(#offScreen, 0, "everything on a landscape phone screen: " .. table.concat(offScreen, "; "))
		-- The rest of the reveal still plays to its end card.
		local closed = viewer.waitFor(function()
			local menu = revealGui:FindFirstChild("RevealMenu", true)
			if menu then
				menu.Activated:Fire()
				return true
			end
			local tap = revealGui:FindFirstChild("Tap", true)
			if tap then
				tap.Activated:Fire()
			end
			return false
		end, 30)
		ok(closed, "the reveal reaches its end card")
		ok(viewer.waitFor(function()
			return result ~= nil
		end, 3) and result == "Menu", "and closes: " .. tostring(result))
		local clean, report = viewer.noErrors()
		ok(clean, report)
	end)

	test("Exploring on a touch screen, the tutorial tip stays clear of the thumbstick and jump button", function()
		-- Phase 11 bug: the tip sat at the bottom centre, over Roblox's touch controls.
		-- Their real places (PlayerModule): the dynamic thumbstick takes the left 40%
		-- below the top third in landscape, the bottom 40% in portrait; the jump
		-- button is 70 px, 95 px from the right and 90 from the bottom, on screens up
		-- to 500 px, otherwise 120 px, 170 px from the right and 210 from the bottom.
		local function controls(w, h)
			local zones = {}
			if w > h then
				table.insert(zones, { Name = "thumbstick", X1 = 0, Y1 = h / 3, X2 = w * 0.4, Y2 = h })
			else
				table.insert(zones, { Name = "thumbstick", X1 = 0, Y1 = h * 0.6, X2 = w, Y2 = h })
			end
			if math.min(w, h) <= 500 then
				table.insert(zones, { Name = "jump button", X1 = w - 95, Y1 = h - 90, X2 = w - 25, Y2 = h - 20 })
			else
				table.insert(zones, { Name = "jump button", X1 = w - 170, Y1 = h - 210, X2 = w - 50, Y2 = h - 90 })
			end
			return zones
		end
		local devices = {
			{ Name = "phone (landscape)", W = 844, H = 390 },
			{ Name = "small phone (landscape)", W = 667, H = 375 },
			{ Name = "phone (portrait)", W = 390, H = 844 },
			{ Name = "tablet (landscape)", W = 1024, H = 768 },
		}
		for i, device in ipairs(devices) do
			local explorer = bootClient(server6, 7603 + i, "Explorer" .. i, { Touch = true, Viewport = V2(device.W, device.H) })
			explorer.DataService.Update(explorer.player, function(d)
				d.Tutorial.Step = 4 -- the first four tips seen
			end)
			task.wait(0.3)
			explorer.click(explorer.button(explorer.screen("Menu"), "Explore Lifeville"), 0.4)
			eq(explorer.UI.Current(), "Explore")
			-- The tip that was showing fades out as the exploring tip (5) comes in.
			local function exploringTip()
				for _, child in ipairs(explorer.gui.CYL_Overlay.Root:GetChildren()) do
					local count = child.Name == "TutorialTip" and child.Visible ~= false and child:FindFirstChild("Count")
					if count and count.Text:find("Tip 5 of", 1, true) then
						return child
					end
				end
				return nil
			end
			ok(explorer.waitFor(function()
				return exploringTip() ~= nil
			end, 4), device.Name .. ": the exploring tip shows")
			local tip = exploringTip()
			local L = GL.compute(explorer.gui, { X = 0, Y = 0, W = device.W, H = device.H })
			local r = tip and L.rects[tip]
			ok(r, device.Name .. ": laid out")
			if r then
				for _, zone in ipairs(controls(device.W, device.H)) do
					local overlaps = r.X < zone.X2 and r.X + r.W > zone.X1 and r.Y < zone.Y2 and r.Y + r.H > zone.Y1
					ok(not overlaps, ("%s: the tip (%d,%d %dx%d) is clear of the %s"):format(device.Name, r.X, r.Y, r.W, r.H, zone.Name))
				end
				ok(r.X >= 0 and r.Y + r.H <= device.H and r.X + r.W <= device.W, device.Name .. ": on screen")
				local bar = explorer.screen("Explore"):FindFirstChild("TopBar", true)
				local br = bar and L.rects[bar]
				ok(br and r.Y >= br.Y + br.H, device.Name .. ": below the explore bar")
				-- Both buttons still fit on their row.
				for _, name in ipairs({ "GotIt", "SkipTutorial" }) do
					local button = tip:FindFirstChild(name, true)
					local b = button and L.rects[button]
					ok(b and b.X >= r.X and b.X + b.W <= r.X + r.W + 0.5, device.Name .. ": " .. name .. " inside the tip")
				end
			end
			local clean, report = explorer.noErrors()
			ok(clean, report)
		end
	end)
	server6.close()

	section("Phase 11 fixes: friends' reveal moments")
	local server10 = newServer("fixes-moments")
	local dot = bootClient(server10, 7901, "Dot", { Others = { { UserId = 7902, Name = "Eve" } } })
	-- Eve plays on the server side only: the test makes her choices for her.
	local eve = server10.addPlayer(7902, "Eve")
	local DS10 = server10.require("ServerScriptService.Server.Services.DataService")
	local LS10 = server10.require("ServerScriptService.Server.Services.LifeService")
	local Party10 = server10.require("ServerScriptService.Server.Services.PartyService")
	local Futures10 = server10.require("ReplicatedStorage.Shared.Util.Futures")
	local DT10 = server10.require("ReplicatedStorage.Shared.Data.DataTemplate")
	local momentRemote = server10.game:GetService("ReplicatedStorage").Remotes.FriendMoment
	local function dotOverlay()
		return dot.gui.CYL_Overlay.Root
	end
	local function revealRoot()
		return dot.gui.CYL_Reveal.Root
	end
	local function revealPlaying()
		return dot.client.require("StarterPlayerScripts.Client.Controllers.RevealController").IsPlaying()
	end
	-- One of Eve's decisions; returns the outcome.
	local function eveChooses()
		local okS, sc = LS10.GetScenario(eve)
		assert(okS, "GetScenario: " .. tostring(sc))
		for _, c in ipairs(sc.Choices) do
			if not c.Locked then
				local okC, out = LS10.MakeChoice(eve, sc.Id, c.Id)
				assert(okC, "MakeChoice: " .. tostring(out))
				return out
			end
		end
		error("no open choice in " .. sc.Id)
	end
	local function eveFinishesAStage()
		for _ = 1, 40 do
			local out = eveChooses()
			if out.StageCompleted then
				return out
			end
		end
		error("Eve never finished a stage")
	end
	local function momentsTo(player)
		local n = 0
		for _, f in ipairs(momentRemote.Fired) do
			if f.Player == player then
				n += 1
			end
		end
		return n
	end
	local function card(text: string)
		return H.find(dotOverlay(), function(d)
			return d.ClassName == "CanvasGroup" and d.Name:sub(1, 6) == "Moment" and dot.label(d, text) ~= nil
		end)
	end

	test("Circle friends are offered each other's Life Reveals, and privacy settings are respected", function()
		task.wait(0.2)
		DS10.Update(dot.player, function(d)
			d.Tutorial.Completed = true
		end)
		DS10.Update(eve, function(d)
			d.Tutorial.Completed = true
			d.Slots.Slot1 = DT10.NewLife("Eve Life", 4242)
			d.ActiveSlot = "Slot1"
		end)
		dot.startLife("Dot Life")
		eq(dot.UI.Current(), "Game")
		-- Eve invites Dot into her Life Circle; Dot joins from the card.
		ok(Party10.Invite(eve, 7901), "Eve's invite was sent")
		ok(dot.waitFor(function()
			return dotOverlay():FindFirstChild("AcceptInvite", true) ~= nil
		end, 3), "Dot sees the invite")
		dot.click(dotOverlay():FindFirstChild("AcceptInvite", true), 0.5)
		ok(Party10.SameParty(dot.player, eve), "they share a circle")

		-- 1. Eve finishes Childhood: Dot is offered her reveal; Eve isn't sent her own.
		local out = eveFinishesAStage()
		local record = DS10.Get(eve).Slots.Slot1.Reveals[1]
		local best = Futures10.Sorted(record.Predictions)[1]
		ok(dot.waitFor(function()
			return card("Eve just had a Life Reveal") ~= nil
		end, 3), "Dot gets a card about Eve's reveal")
		local stageCard = card("Eve just had a Life Reveal")
		ok(dot.label(stageCard, out.CompletedStageName), "it names the stage: " .. out.CompletedStageName)
		ok(dot.label(stageCard, ("%s %s (%d%%)"):format(best.Icon, best.Title, best.Pct)), "and her most likely future")
		eq(momentsTo(dot.player), 1, "one moment to Dot")
		eq(momentsTo(eve), 0, "none to Eve herself")

		-- Watching it plays a short reveal of EVE's futures.
		dot.click(stageCard:FindFirstChild("WatchMoment", true), 0.3)
		ok(dot.waitFor(revealPlaying, 2), "the reveal starts")
		ok(revealRoot():FindFirstChild("FriendTitle", true), "with a title")
		ok(dot.waitFor(function()
			local row = revealRoot():FindFirstChild(best.Id, true)
			local pct = row and row:FindFirstChild("Pct")
			return pct ~= nil and pct.Text:sub(1, #tostring(best.Pct) + 1) == best.Pct .. "%"
		end, 6), "her top future fills to " .. best.Pct .. "%")
		ok(dot.waitFor(function()
			local h = revealRoot():FindFirstChild("FriendHeadline", true)
			return h ~= nil and h.Text:sub(1, 3) == "Eve"
		end, 4), "the headline is about Eve, not 'you'")
		dot.click(revealRoot():FindFirstChild("RevealSkip", true), 0.3)
		ok(dot.waitFor(function()
			return revealRoot():FindFirstChild("FriendClose", true) ~= nil
		end, 4), "the end card offers Close")
		dot.click(revealRoot():FindFirstChild("FriendClose", true), 0.3)
		ok(not revealPlaying() and dot.gui.CYL_Reveal.Enabled == false, "and closes")

		-- 2. Eve keeps her reveals to herself: nothing is shared.
		DS10.Update(eve, function(d)
			d.Privacy.ShareReveals = "Nobody"
		end)
		eveFinishesAStage()
		task.wait(0.6)
		eq(momentsTo(dot.player), 1, "no moment while her reveals are private")
		eq(card("Eve just had a Life Reveal"), nil, "and no card")

		-- 3. Eve's whole life ends. Her ending is shared (Life history), her money isn't (My life stats).
		DS10.Update(eve, function(d)
			d.Privacy.ShareReveals = "Friends"
			d.Privacy.ShareStats = "Nobody"
		end)
		local final
		for _ = 1, 80 do
			final = eveChooses()
			if final.LifeCompleted then
				break
			end
		end
		ok(final.LifeCompleted, "Eve's life is complete")
		ok(dot.waitFor(function()
			return card("Eve's life is complete!") ~= nil
		end, 3), "Dot is offered Eve's final reveal")
		local finalCard = card("Eve's life is complete!")
		ok(dot.label(finalCard, final.Final.Ending.Title), "it names her ending")
		dot.click(finalCard:FindFirstChild("WatchMoment", true), 0.3)
		ok(dot.waitFor(function()
			return revealRoot():FindFirstChild("FriendEnding", true) ~= nil
		end, 5), "the ending step shows")
		eq(revealRoot():FindFirstChild("FriendEnding", true).Text, string.upper(final.Final.Ending.Title))
		ok(dot.waitFor(function()
			return revealRoot():FindFirstChild("FriendFacts", true) ~= nil
		end, 6), "then the facts of her life")
		local facts = revealRoot():FindFirstChild("FriendFacts", true)
		ok(facts and facts.Text:find(final.Final.Career, 1, true), "with her career: " .. (facts and facts.Text or "?"))
		ok(facts and not facts.Text:find("💰", 1, true) and not facts.Text:find("Happiness", 1, true), "but not her money or happiness: " .. (facts and facts.Text or "?"))
		dot.click(revealRoot():FindFirstChild("RevealSkip", true), 0.3)
		ok(dot.waitFor(function()
			return revealRoot():FindFirstChild("FriendCompare", true) ~= nil
		end, 4), "the end card offers Compare")

		-- Compare: side by side, with the choices that made each life.
		dot.click(revealRoot():FindFirstChild("FriendCompare", true), 0.6)
		local modal = dot.waitFor(function()
			local m = dotOverlay():FindFirstChild("FutureModal")
			return m ~= nil and dot.label(m, "HOW YOU EACH GOT HERE") ~= nil
		end, 4) and dotOverlay():FindFirstChild("FutureModal")
		ok(modal, "the comparison opens")
		if modal then
			ok(dot.label(modal, "You vs Eve"), "against Eve")
			local choices = 0
			for _, d in ipairs(modal:GetDescendants()) do
				if d.Name == "Choice" then
					choices += 1
				end
			end
			ok(choices >= 3, "it lists the big choices (" .. choices .. ")")
			ok(dot.label(modal, "keeps their exact stats private"), "and still hides her stats")
		end
		local clean, report = dot.noErrors()
		ok(clean, report)
	end)
	server10.close()

	section("Phase 11 fixes: the criminal path")
	test("A crook's Future panel says plainly how likely an arrest is", function()
		local server11 = newServer("fixes-crime")
		local crookApp = bootClient(server11, 8001, "Rook")
		crookApp.DataService.Update(crookApp.player, function(d)
			d.Tutorial.Completed = true
		end)
		crookApp.startLife("Rook Life")
		eq(crookApp.UI.Current(), "Game")
		local function openFuture()
			crookApp.click(crookApp.screen("Game").HUD:FindFirstChild("Future", true), 0.4)
			return crookApp.gui.CYL_Overlay.Root:FindFirstChild("FutureModal")
		end
		local function closeFuture(modal)
			crookApp.click(modal:FindFirstChild("Close", true), 0.4)
		end
		-- An honest life: no arrest line.
		local modal = openFuture()
		ok(modal, "the Future panel opens")
		eq(modal and modal:FindFirstChild("ArrestRisk", true), nil, "no arrest risk for an honest life")
		if modal then
			closeFuture(modal)
		end
		-- The same life in a crime career.
		crookApp.DataService.Update(crookApp.player, function(d)
			local life = d.Slots[d.ActiveSlot]
			life.Career = { Id = "Criminal", Level = 1, YearsInRole = 0 }
			life.Stats.Intelligence = 50
		end)
		task.wait(0.4)
		modal = openFuture()
		local line = modal and modal:FindFirstChild("ArrestRisk", true)
		ok(line, "a crook is told the risk")
		ok(line and line.Text:find("5%", 1, true), "about 5% a year: " .. (line and line.Text or "?"))
		local clean, report = crookApp.noErrors()
		ok(clean, report)
		server11.close()
	end)

	section("Phase 11 fixes: free time")
	test("After studying every day, the People panel shows one action and says why", function()
		local server12 = newServer("fixes-freetime")
		local student = bootClient(server12, 8101, "Sam")
		student.DataService.Update(student.player, function(d)
			d.Tutorial.Completed = true
		end)
		student.startLife("Sam Life")
		local LS = server12.require("ServerScriptService.Server.Services.LifeService")
		student.DataService.Update(student.player, function(d)
			local life = d.Slots[d.ActiveSlot]
			life.Stage, life.Age = 2, 15
			life.CurrentScenario = "T_Exams"
		end)
		ok((LS.MakeChoice(student.player, "T_Exams", "Hard")), "studied every day")
		task.wait(0.4)
		student.click(student.screen("Game").HUD:FindFirstChild("People", true), 0.4)
		local modal = student.gui.CYL_Overlay.Root:FindFirstChild("PeopleModal")
		ok(modal, "the People panel opens")
		ok(modal and student.label(modal, "1 action left before your next decision"), "one action this turn")
		local why = modal and modal:FindFirstChild("FreeTimeWhy", true)
		ok(why and why.Text:find("Study every day", 1, true), "and why: " .. (why and why.Text or "?"))
		if modal then
			student.click(modal:FindFirstChild("Close", true), 0.4)
		end
		-- Lifeville's bar counts the same way.
		student.click(student.screen("Game").HUD:FindFirstChild("Explore", true), 0.8)
		eq(student.UI.Current(), "Explore")
		ok(student.waitFor(function()
			return student.label(student.screen("Explore"), "⚡ 1/1 actions") ~= nil
		end, 3), "the explore bar shows 1/1 actions")
		local clean, report = student.noErrors()
		ok(clean, report)
		server12.close()
	end)
end
