--[[
	Phase 11 performance tests. Called from tests/run.luau.
	Each test checks one optimisation, and that nothing changed for the player.
]]

local task = require("@lune/task")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")
	local unit = H.new({ Quiet = true })
	local Delta = unit.require("ReplicatedStorage.Shared.Util.Delta")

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
		local client = H.new({ Quiet = true, IsServer = false, Viewport = options.Viewport, Touch = options.Touch })
		client.makeLocalPlayer(userId, name)
		H.bridge(server, client, serverPlayer, options.Latency)
		client.run("StarterPlayerScripts.Client.Main")
		task.wait(1.3)
		local app = {
			server = server,
			client = client,
			player = serverPlayer,
			UI = client.require("StarterPlayerScripts.Client.Controllers.UIController"),
			Data = client.require("StarterPlayerScripts.Client.Controllers.DataController"),
			DataService = server.require("ServerScriptService.Server.Services.DataService"),
			gui = client.game.Players.LocalPlayer.PlayerGui,
		}
		function app.screen(screenName: string)
			return H.screen(app.gui, screenName)
		end
		function app.button(root, text: string)
			return H.find(root, function(d)
				local label = d:IsA("GuiButton") and d:FindFirstChild("Label")
				return label and type(label.Text) == "string" and label.Text:find(text, 1, true) ~= nil
			end)
		end
		function app.click(button, wait: number?)
			assert(button, "click: no such button")
			button.Activated:Fire()
			task.wait(wait or 0.1)
		end
		function app.waitFor(predicate, timeout: number?)
			local deadline = os.clock() + (timeout or 4)
			while not predicate() and os.clock() < deadline do
				task.wait(0.03)
			end
			return predicate()
		end
		function app.startLife(lifeName: string)
			app.click(app.button(app.screen("Menu"), "Play"), 0.3)
			local box = H.find(app.screen("NameEntry"), function(d)
				return d.ClassName == "TextBox"
			end)
			box.Text = lifeName
			app.click(app.button(app.screen("NameEntry"), "Start Life"), 0.8)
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

	-- Deep comparison; returns false and where they first differ.
	local function same(a, b, path: string?): (boolean, string?)
		path = path or "root"
		if type(a) ~= "table" or type(b) ~= "table" then
			if a == b then
				return true
			end
			return false, ("%s: %s vs %s"):format(path, tostring(a), tostring(b))
		end
		for k, v in pairs(a) do
			local equal, where = same(v, b[k], path .. "." .. tostring(k))
			if not equal then
				return false, where
			end
		end
		for k, v in pairs(b) do
			if a[k] == nil then
				return false, ("%s.%s: missing vs %s"):format(path, tostring(k), tostring(v))
			end
		end
		return true
	end

	local function deepCopy(v)
		if type(v) ~= "table" then
			return v
		end
		local c = {}
		for k, x in pairs(v) do
			c[k] = deepCopy(x)
		end
		return c
	end

	-- ==================================================================
	section("Phase 11 performance: sending only what changed")

	test("Delta: any change to save-like data comes out the same on the other side", function()
		local rng = H.Random.new(1101)
		local nextId = 0
		local function word()
			return ({ "Alex", "Sam", "Doctor", "Plan", "Ok", "", "🎉" })[rng:NextInteger(1, 7)]
		end
		local function value(depth: number)
			local r = rng:NextNumber()
			if depth > 3 or r < 0.45 then
				local kind = rng:NextInteger(1, 3)
				return if kind == 1 then rng:NextInteger(-5, 50) elseif kind == 2 then word() else rng:NextNumber() < 0.5
			elseif r < 0.7 then
				local list = {}
				for i = 1, rng:NextInteger(0, 6) do
					if rng:NextNumber() < 0.6 then
						nextId += 1
						list[i] = { Id = nextId, Name = word(), Bond = rng:NextInteger(0, 100) }
					else
						list[i] = word() .. i
					end
				end
				return list
			else
				local record = {}
				for _ = 1, rng:NextInteger(0, 5) do
					record[word() .. rng:NextInteger(1, 4)] = value(depth + 1)
				end
				return record
			end
		end
		-- Changes like the game makes: edit, add, remove, grow and trim lists.
		local function mutate(t, depth: number)
			local keys = {}
			for k in pairs(t) do
				table.insert(keys, k)
			end
			local isList = t[1] ~= nil
			local r = rng:NextNumber()
			if isList and r < 0.2 then
				for _ = 1, rng:NextInteger(1, 3) do
					if #t > 0 then
						table.remove(t, 1) -- a capped log dropping its oldest
					end
				end
				nextId += 1
				table.insert(t, { Id = nextId, Name = word() })
			elseif isList and r < 0.35 then
				if #t > 0 then
					table.remove(t, rng:NextInteger(1, #t)) -- someone leaves
				end
			elseif isList and r < 0.45 then
				nextId += 1
				table.insert(t, 1, { Id = nextId }) -- new at the front
			elseif isList and r < 0.5 then
				table.clear(t)
			elseif #keys > 0 and r < 0.8 then
				local k = keys[rng:NextInteger(1, #keys)]
				if type(t[k]) == "table" and depth < 4 and rng:NextNumber() < 0.7 then
					mutate(t[k], depth + 1)
				elseif isList then
					t[k] = { Id = -k, Name = word() }
				else
					t[k] = if rng:NextNumber() < 0.2 then nil else value(depth + 1)
				end
			elseif not isList then
				t[word() .. "_new"] = value(depth + 1)
			end
		end
		local maxOps = 0
		for trial = 1, 1500 do
			local old = { Slots = { Slot1 = value(1), Slot2 = false }, Coins = 100, LifeHistory = value(2), Settings = value(1) }
			local new = deepCopy(old)
			for _ = 1, rng:NextInteger(1, 6) do
				mutate(new, 0)
			end
			local before = deepCopy(old)
			local ops = Delta.Diff(old, new)
			maxOps = math.max(maxOps, #ops)
			local applied, changed = Delta.Apply(old, deepCopy(ops)) -- as if sent over the network
			local equal, where = same(applied, new)
			if not equal then
				error(("trial %d: result differs at %s"):format(trial, tostring(where)))
			end
			local untouched, whereOld = same(old, before)
			if not untouched then
				error(("trial %d: Apply changed the old copy at %s"):format(trial, tostring(whereOld)))
			end
			for _, op in ipairs(ops) do
				ok(changed[op.P[1]], "changed lists every top-level key touched")
			end
			if #ops == 0 then
				ok(same(old, new), "no ops only when nothing changed")
			end
		end
		ok(maxOps > 0, "changes were made")
	end)

	test("Delta: a capped list that drops its oldest entry costs two ops, not thirty", function()
		local history = {}
		for i = 1, 30 do
			history[i] = { Id = i, Name = "Life " .. i, Notes = string.rep("x", 200) }
		end
		local old = { LifeHistory = history }
		local new = deepCopy(old)
		table.remove(new.LifeHistory, 1)
		table.insert(new.LifeHistory, { Id = 31, Name = "Life 31" })
		local ops = Delta.Diff(old, new)
		eq(#ops, 2, "a shift and the new entry")
		eq(ops[1].S, 1)
		local applied = Delta.Apply(old, ops)
		ok(same(applied, new))
		eq(#old.LifeHistory, 30, "old copy untouched")
	end)

	test("Delta: an op that doesn't fit is refused, not half-applied", function()
		local old = { Coins = 1, Slots = { Slot1 = { Money = 5 } } }
		local result, problem = Delta.Apply(old, { { P = { "Coins" }, V = 2 }, { P = { "Missing", "X" }, V = 1 } })
		eq(result, nil)
		ok(problem, "says why")
		eq(old.Coins, 1, "nothing changed")
		eq(Delta.Apply(old, { { P = { "Slots", "Slot1", "Money" }, S = 1 } }), nil, "a shift needs a list")
		eq(Delta.Apply(old, { { P = {} } }), nil, "an empty path is refused")
	end)

	local server1 = newServer("perf-delta")
	local app = bootClient(server1, 9101, "Pat")

	test("A client gets one full copy when it joins, then only patches", function()
		ok(app.Data.Get(), "the client has its data")
		local fullPushes = 0
		for _, f in ipairs(server1.remote("DataSnapshot").Fired) do
			if f.Player == app.player then
				fullPushes += 1
			end
		end
		eq(fullPushes, 0, "no extra full copy pushed: the client's own GetData was enough")
		app.startLife("Pat")
		ok(app.waitFor(function()
			local life = app.Data.GetActiveLife()
			return life and life.Name == "Pat"
		end), "the new life arrived as a patch")
		local patches = 0
		for _, f in ipairs(server1.remote("DataPatch").Fired) do
			if f.Player == app.player then
				patches += 1
			end
		end
		ok(patches > 0, "patches were sent")
		local equal, where = same(app.Data.Get(), app.DataService.Snapshot(app.player))
		ok(equal, "client copy matches the server: " .. tostring(where))
	end)

	test("After real play the client's copy is exactly the server's", function()
		local LS = server1.require("ServerScriptService.Server.Services.LifeService")
		local Shop = server1.require("ServerScriptService.Server.Services.ShopService")
		local rng = H.Random.new(5)
		for step = 1, 14 do
			local life = app.DataService.GetActiveLife(app.player)
			if #life.People > 0 then
				LS.Interact(app.player, life.People[rng:NextInteger(1, #life.People)].Id, "Talk")
			end
			local okS, sc = LS.GetScenario(app.player)
			ok(okS, "scenario")
			local open = {}
			for _, c in ipairs(sc.Choices) do
				if not c.Locked then
					table.insert(open, c)
				end
			end
			LS.MakeChoice(app.player, sc.Id, open[rng:NextInteger(1, #open)].Id)
			if step == 4 then
				Shop.Buy(app.player, "Fx_Confetti")
			elseif step == 8 then
				LS.SetFocus(app.player, "Career")
			end
			-- Rewards for a decision (achievements, challenges) can follow a moment later.
			local equal, where = false, nil
			local deadline = os.clock() + 2
			repeat
				task.wait(0.1)
				equal, where = same(app.Data.Get(), app.DataService.Snapshot(app.player))
			until equal or os.clock() > deadline
			if not equal then
				error(("after step %d the copies differ at %s"):format(step, tostring(where)))
			end
		end
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	test("Patches that arrive out of order are applied in order", function()
		local remote = app.client.game:GetService("ReplicatedStorage").Remotes.DataPatch
		local seq = app.Data.Seq()
		local coins = app.Data.Get().Coins
		remote.OnClientEvent:Fire({ Seq = seq + 2, Ops = { { P = { "Coins" }, V = coins + 2 } } })
		task.wait(0.05)
		eq(app.Data.Get().Coins, coins, "waits for the one before it")
		remote.OnClientEvent:Fire({ Seq = seq + 1, Ops = { { P = { "Coins" }, V = coins + 1 }, { P = { "Settings", "PerfTest" }, V = true } } })
		task.wait(0.05)
		eq(app.Data.Seq(), seq + 2, "both applied")
		eq(app.Data.Get().Coins, coins + 2, "in order")
		eq(app.Data.Get().Settings.PerfTest, true)
		-- Those were made up, so ask for the real thing again.
		app.Data.Resync()
		ok(app.waitFor(function()
			return app.Data.Get().Settings.PerfTest == nil
		end), "a fresh copy replaces them")
		ok(same(app.Data.Get(), app.DataService.Snapshot(app.player)), "matches the server again")
	end)

	test("A missing patch is replaced by a fresh full copy", function()
		local remote = app.client.game:GetService("ReplicatedStorage").Remotes.DataPatch
		local before = app.Data.ResyncAfter
		app.Data.ResyncAfter = 0.3
		local seq = app.Data.Seq()
		remote.OnClientEvent:Fire({ Seq = seq + 3, Ops = { { P = { "Coins" }, V = -1 } } })
		task.wait(0.05)
		ok(app.Data.Get().Coins ~= -1, "not applied while one is missing")
		ok(app.waitFor(function()
			return app.Data.Seq() ~= seq
		end, 2), "fetched a fresh copy after waiting")
		ok(same(app.Data.Get(), app.DataService.Snapshot(app.player)), "matches the server")
		-- And patches keep flowing afterwards.
		app.DataService.Update(app.player, function(d)
			d.Coins += 7
		end)
		local want = app.DataService.Get(app.player).Coins
		ok(app.waitFor(function()
			return app.Data.Get().Coins == want
		end), "the next real patch applies")
		-- A patch that doesn't fit the client's copy also gets a fresh copy.
		seq = app.Data.Seq()
		remote.OnClientEvent:Fire({ Seq = seq + 1, Ops = { { P = { "NoSuchKey", "Deeper" }, V = 1 } } })
		ok(app.waitFor(function()
			return app.Data.Seq() ~= seq
		end, 2), "resynced")
		ok(same(app.Data.Get(), app.DataService.Snapshot(app.player)), "still matches")
		app.Data.ResyncAfter = before
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	test("Saved settings are used as soon as the first copy arrives", function()
		-- The client's own GetData answer can arrive before the settings code
		-- starts listening; the saved volume must still be picked up straight away.
		local serverS = newServer("perf-settings")
		local player = serverS.addPlayer(9150, "Vol")
		task.wait(0.1)
		local DS = serverS.require("ServerScriptService.Server.Services.DataService")
		DS.Update(player, function(d)
			d.Settings.MusicVolume = 0.3
		end)
		local client = H.new({ Quiet = true, IsServer = false })
		client.makeLocalPlayer(9150, "Vol")
		H.bridge(serverS, client, player)
		client.run("StarterPlayerScripts.Client.Main")
		task.wait(1.0)
		local Settings = client.require("StarterPlayerScripts.Client.Controllers.SettingsController")
		eq(Settings.Get("MusicVolume"), 0.3, "saved volume adopted with no further updates")
		eq(#client.errors, 0, table.concat(client.errors, "\n"))
		serverS.close()
	end)

	test("A client that never asks still gets one full copy, after a short wait", function()
		-- Normally the client fetches its first copy itself (GetData). If it
		-- doesn't, the server pushes one after Config.FirstCopyFallback, and
		-- not before: changes made in the meantime don't send extra copies.
		local serverF = newServer("perf-fallback")
		serverF.require("ReplicatedStorage.Shared.Config").FirstCopyFallback = 0.8
		local DS = serverF.require("ServerScriptService.Server.Services.DataService")
		local player = serverF.addPlayer(9160, "Slow")
		local started = os.clock()
		while not DS.IsLoaded(player) and os.clock() - started < 2 do
			task.wait(0.02)
		end
		ok(DS.IsLoaded(player), "profile loaded")
		local function fired(name: string)
			local list = {}
			for _, f in ipairs(serverF.remote(name).Fired) do
				if f.Player == player then
					table.insert(list, f.Args)
				end
			end
			return list
		end
		DS.Update(player, function(d)
			d.Coins += 7
		end)
		task.wait(0.4) -- longer than the throttle
		eq(#fired("DataSnapshot"), 0, "no full copy before the fallback time")
		eq(#fired("DataPatch"), 0, "no patch either: there's nothing to patch yet")
		task.wait(0.7)
		local snapshots = fired("DataSnapshot")
		eq(#snapshots, 1, "one full copy after the fallback time")
		local args = snapshots[1] or {}
		ok(type(args[1]) == "table" and args[1].Coins == DS.Get(player).Coins, "with the latest data")
		eq(args[2], 1, "numbered so patches can follow it")
		DS.Update(player, function(d)
			d.Coins += 1
		end)
		task.wait(0.4)
		eq(#fired("DataSnapshot"), 1, "still one full copy")
		local patches = fired("DataPatch")
		eq(#patches, 1, "the next change is a patch")
		eq(patches[1] and patches[1][1].Seq, 2, "numbered after the full copy")
		serverF.close()
	end)

	test("Screens are told which part of the data changed", function()
		local seen = {}
		local connection = app.Data.Changed:Connect(function(_, changed)
			table.insert(seen, changed or "all")
		end)
		app.DataService.Update(app.player, function(d)
			d.Coins += 1
		end)
		task.wait(0.3)
		connection:Disconnect()
		eq(#seen, 1)
		local changed = seen[1]
		ok(type(changed) == "table" and changed.Coins, "coins changed")
		ok(not app.Data.Touches(changed, "Inventory", "LifeHistory"), "nothing else")
		ok(not app.Data.LifeChanged(changed), "not the life")
		ok(app.Data.Touches(nil, "Inventory"), "nil means everything")
	end)

	server1.close()

	-- ==================================================================
	section("Phase 11 performance: screens rebuild only when they need to")
	local server2 = newServer("perf-screens")
	local sky = bootClient(server2, 9201, "Sky")
	local function count(root): number
		return #root:GetDescendants()
	end

	test("Typing in the shop search shows and hides cards instead of rebuilding them", function()
		sky.click(sky.button(sky.screen("Menu"), "Shop"), 0.4)
		eq(sky.UI.Current(), "Shop")
		local shop = sky.screen("Shop")
		local unicorn = shop:FindFirstChild("Item_Pet_Unicorn", true)
		local dog = shop:FindFirstChild("Item_Pet_Dog", true)
		local before = count(shop)
		local box = shop:FindFirstChild("ShopSearch", true)
		for _, text in ipairs({ "u", "un", "uni", "unic", "unico", "unicorn" }) do
			box.Text = text
			task.wait(0.02)
		end
		eq(count(shop), before, "nothing created or destroyed while typing")
		eq(shop:FindFirstChild("Item_Pet_Unicorn", true), unicorn, "the same card, kept")
		ok(unicorn.Visible and not dog.Visible, "only the unicorn is shown")
		box.Text = ""
		task.wait(0.05)
		ok(dog.Visible, "every card is back")
	end)

	test("Buying an item redraws the shop once", function()
		local shop = sky.screen("Shop")
		local overlay = sky.gui.CYL_Overlay.Root
		local seen, last = 0, shop:FindFirstChild("Item_Acc_Cap", true)
		local watching = true
		task.spawn(function()
			while watching do
				local card = shop:FindFirstChild("Item_Acc_Cap", true)
				if card ~= last then
					seen += 1
					last = card
				end
				task.wait(0.01)
			end
		end)
		local log = {}
		local conn = sky.Data.Changed:Connect(function(_, changed)
			local keys = {}
			for k in pairs(changed or { ALL = true }) do
				table.insert(keys, k)
			end
			table.sort(keys)
			table.insert(log, table.concat(keys, ","))
		end)
		sky.click(shop:FindFirstChild("Item_Acc_Cap", true), 0.3)
		sky.click(overlay:FindFirstChild("ItemModal"):FindFirstChild("Buy", true), 0.3)
		sky.click(sky.button(overlay:FindFirstChild("ConfirmModal"), "Buy"), 1.0)
		watching = false
		conn:Disconnect()
		eq(#log, 1, "one data change: " .. table.concat(log, " | "))
		eq(sky.DataService.Get(sky.player).Inventory.Owned.Acc_Cap, true, "bought")
		eq(seen, 1, "the grid was rebuilt once")
		eq(shop:FindFirstChild("Item_Acc_Cap", true).Price.Text, "✅ Equipped", "and shows the new state")
		sky.UI.ClosePanel()
		task.wait(0.3)
	end)

	test("A change a screen doesn't show leaves it alone", function()
		local shop = sky.screen("Shop")
		local card = shop:FindFirstChild("Item_Pet_Dog", true)
		sky.DataService.Update(sky.player, function(d)
			d.Settings.MusicVolume = 0.42 -- not something the shop shows
		end)
		task.wait(0.4)
		eq(shop:FindFirstChild("Item_Pet_Dog", true), card, "not rebuilt")
		sky.DataService.Update(sky.player, function(d)
			d.Coins += 5
		end)
		task.wait(0.4)
		ok(shop:FindFirstChild("Item_Pet_Dog", true) ~= card, "rebuilt for a coin change (prices may now be affordable)")
		local chip = shop:FindFirstChild("Coins", true)
		ok(chip.Label.Text:find(tostring(sky.DataService.Get(sky.player).Coins), 1, true) or chip.Label.Text:find(",", 1, true), "the balance updated")
		local good, errors = sky.noErrors()
		ok(good, errors)
	end)

	test("Re-applying the same UI scale doesn't rebuild the screen", function()
		local shop = sky.screen("Shop")
		local card = shop:FindFirstChild("Item_Pet_Dog", true)
		sky.UI.SetUserScale(1)
		task.wait(0.1)
		eq(shop:FindFirstChild("Item_Pet_Dog", true), card, "same scale: kept")
		sky.UI.SetUserScale(1.2)
		task.wait(0.1)
		ok(shop:FindFirstChild("Item_Pet_Dog", true) ~= card, "a new scale: rebuilt to fit")
		sky.UI.SetUserScale(1)
		task.wait(0.1)
	end)

	-- ==================================================================
	section("Phase 11 performance: CanvasGroups only while something fades")
	local Anim = sky.client.require("StarterPlayerScripts.Client.UILib.Anim")
	local function canvasGroups(root): { Instance }
		local out = {}
		for _, d in ipairs(root:GetDescendants()) do
			if d.ClassName == "CanvasGroup" then
				table.insert(out, d)
			end
		end
		return out
	end
	-- Screens, dialogs and fade holders that cover (nearly) the whole screen.
	local function bigGroups(): number
		local n = 0
		for _, gui in ipairs({ sky.gui.CYL_Main, sky.gui.CYL_Overlay }) do
			for _, group in ipairs(canvasGroups(gui)) do
				if group:GetAttribute("CYL_Fade") or (group.Size.X.Scale >= 0.99 and group.Size.Y.Scale >= 0.99) then
					n += 1
				end
			end
		end
		return n
	end

	test("Screens are plain Frames; only a fading screen sits in a CanvasGroup, for the fade", function()
		sky.UI.Show("Menu")
		task.wait(0.4)
		eq(bigGroups(), 0, "nothing full-screen is a CanvasGroup once fades finish")
		for _, child in ipairs(sky.gui.CYL_Main.Root:GetChildren()) do
			ok(child.ClassName ~= "CanvasGroup", child.Name .. " is not a CanvasGroup")
		end
		sky.UI.Show("Settings")
		local holder = sky.gui.CYL_Main.Root:FindFirstChild("Settings")
		ok(holder and holder.ClassName == "CanvasGroup" and holder:GetAttribute("CYL_Fade"), "while fading in, Settings is held in a CanvasGroup of the same name")
		ok(sky.screen("Settings").ClassName == "Frame" and sky.screen("Settings").Parent == holder, "the screen itself is inside it")
		local menuHolder = sky.gui.CYL_Main.Root:FindFirstChild("Menu")
		ok(menuHolder and menuHolder:GetAttribute("CYL_Fade"), "the menu fades out the same way")
		task.wait(0.4)
		eq(bigGroups(), 0, "the CanvasGroups are gone after the fade")
		local settings = sky.gui.CYL_Main.Root:FindFirstChild("Settings")
		ok(settings.ClassName == "Frame" and settings.Visible, "Settings: back in its place, shown")
		local menu = sky.gui.CYL_Main.Root:FindFirstChild("Menu")
		ok(menu.ClassName == "Frame" and not menu.Visible, "Menu: back in its place, hidden")
		local size = settings.Size
		ok(settings.ClipsDescendants and size.X.Scale == 1 and size.Y.Scale == 1 and size.X.Offset == 0 and size.Y.Offset == 0, "full-size and clipped, as the CanvasGroup was")
	end)

	test("Switching screens quickly leaves one screen showing and nothing held", function()
		for _ = 1, 3 do
			sky.UI.Show("Menu")
			task.wait(0.05)
			sky.UI.Show("Settings")
			task.wait(0.02)
			sky.UI.Show("Shop")
		end
		task.wait(0.5)
		eq(bigGroups(), 0, "no CanvasGroups left behind")
		local function showing(): string
			local shown = {}
			for _, child in ipairs(sky.gui.CYL_Main.Root:GetChildren()) do
				if child.Visible and sky.UI.HasScreen(child.Name) then
					table.insert(shown, child.Name)
				end
			end
			table.sort(shown)
			return table.concat(shown, ",")
		end
		eq(showing(), "Shop", "only the last screen is showing")
		local shop = sky.screen("Shop")
		ok(shop.Parent == sky.gui.CYL_Main.Root, "in its place")
		ok(Anim.Holder(shop) == shop, "not held")
		-- Faster than a fade: Settings starts fading out before its fade-in ends.
		sky.UI.Show("Settings")
		sky.UI.Show("Menu")
		sky.UI.Show("Settings")
		task.wait(0.5)
		eq(showing(), "Settings", "an older fade finishing late doesn't hide the screen shown since")
		eq(bigGroups(), 0, "nothing held")
	end)

	test("Dialogs are plain Frames too: the dim fades in, closing fades them out", function()
		local answer = nil
		task.spawn(function()
			answer = sky.UI.Confirm({ Title = "Test", Text = "Sure?", ConfirmText = "Yes" })
		end)
		task.wait(0.05)
		local overlay = sky.gui.CYL_Overlay.Root
		local dim = overlay:FindFirstChild("ConfirmModal")
		ok(dim and dim.ClassName == "Frame", "the dialog is a Frame")
		task.wait(0.3)
		ok(math.abs(dim.BackgroundTransparency - 0.35) < 0.01, "the dim faded in")
		eq(bigGroups(), 0, "no CanvasGroup while it's open")
		sky.click(sky.button(dim, "Yes"), 0.5)
		eq(answer, true)
		eq(overlay:FindFirstChild("ConfirmModal"), nil, "closed and gone")
		local panel = sky.UI.OpenPanel({ Name = "TestPanel", Title = "Test" })
		task.wait(0.3)
		ok(panel.Root.ClassName == "Frame" and math.abs(panel.Root.BackgroundTransparency - 0.35) < 0.01, "a panel is a Frame with a dim")
		eq(bigGroups(), 0)
		sky.UI.ClosePanel()
		task.wait(0.4)
		eq(overlay:FindFirstChild("TestPanel"), nil, "panel gone")
		eq(bigGroups(), 0, "nothing left behind")
	end)

	test("With Reduce animations on, screens switch with no CanvasGroup at all", function()
		Anim.SetReduced(true)
		sky.UI.Show("Menu")
		eq(bigGroups(), 0, "no holder even mid-switch")
		ok(sky.screen("Menu").Visible and not sky.screen("Shop").Visible, "switched at once")
		Anim.SetReduced(false)
		local good, errors = sky.noErrors()
		ok(good, errors)
	end)
	server2.close()
end
