--[[
	Phase 11: phone, tablet, laptop and console layouts.
	Boots the real client on each device shape (with Roblox's top bar and the
	phone's notch taken out of the screen), tours every screen and panel, and
	checks what a player would actually get on that screen:
	  • every button is on the screen (or in a list that scrolls to it);
	  • on touch screens, buttons are big enough to tap;
	  • buttons don't overlap each other;
	  • while walking, no button sits under the jump button or covers the
	    corner the thumbstick is used in;
	  • nothing is left mid-animation (half faded, or shrunk by a press effect).
	Positions come from tests/gui_layout.luau. Called from tests/run.luau.
]]

local task = require("@lune/task")
local GL = require("./gui_layout")

return function(H)
	local test, ok, section = H.test, H.ok, H.section
	local V2 = H.Datatypes.Vector2.new
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")

	-- Sizes are in points, the units Roblox lays out GUIs in.
	local PROFILES = {
		{ Name = "phone portrait", Viewport = V2(390, 844), Touch = true, Safe = { Top = 105, Bottom = 34, DeviceTop = 47 } },
		{ Name = "phone landscape", Viewport = V2(844, 390), Touch = true, Safe = { Top = 58, Left = 47, Right = 47, Bottom = 21 } },
		{ Name = "small phone portrait", Viewport = V2(375, 667), Touch = true, Safe = { Top = 78, DeviceTop = 20 } },
		{ Name = "small phone landscape", Viewport = V2(667, 375), Touch = true, Safe = { Top = 58 } },
		{ Name = "tablet", Viewport = V2(1180, 820), Touch = true, Safe = { Top = 82, Bottom = 20, DeviceTop = 24 } },
		{ Name = "laptop", Viewport = V2(1366, 768), Safe = { Top = 58 } },
		{ Name = "console", Viewport = V2(1920, 1080), Gamepad = true, Safe = { Top = 58 } },
	}
	local MIN_TOUCH = 40 -- smallest tappable side on a touch screen, in points

	local function boot(profile, userId)
		local store = MockDataStore.new()
		local server = H.new({
			Quiet = true,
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
		local serverPlayer = server.addPlayer(userId, "Layla")
		task.wait(0.05)
		local client = H.new({ Quiet = true, IsServer = false, Viewport = profile.Viewport, Touch = profile.Touch, Gamepad = profile.Gamepad, SafeInsets = profile.Safe })
		client.makeLocalPlayer(userId, "Layla")
		H.bridge(server, client, serverPlayer)
		client.run("StarterPlayerScripts.Client.Main")
		task.wait(1.3)
		local app = {
			server = server,
			client = client,
			player = serverPlayer,
			profile = profile,
			UI = client.require("StarterPlayerScripts.Client.Controllers.UIController"),
			Decision = client.require("StarterPlayerScripts.Client.Controllers.DecisionController"),
			DataService = server.require("ServerScriptService.Server.Services.DataService"),
			gui = client.game.Players.LocalPlayer.PlayerGui,
			problems = {},
			audits = {},
			smallest = math.huge,
			smallestName = "",
		}
		return app
	end

	local function rectOf(L, inst)
		return L.rects[inst]
	end

	local function isAncestor(a, b)
		local node = b.Parent
		while node do
			if node == a then
				return true
			end
			node = node.Parent
		end
		return false
	end

	-- Roblox's own touch controls while walking (from its PlayerModule):
	-- the jump button bottom-right, the thumbstick in the bottom-left corner.
	local function touchControls(area)
		local small = math.min(area.W, area.H) <= 500
		local size = if small then 70 else 120
		local jump = {
			X = area.X + area.W - (size * 1.5 - 10),
			Y = area.Y + area.H - (if small then size + 20 else size * 1.75),
			W = size,
			H = size,
		}
		-- Where a thumb rests: the lower-left part of the thumbstick's zone.
		local stick = { X = area.X, Y = area.Y + area.H * 0.55, W = area.W * 0.28, H = area.H * 0.45 }
		return jump, stick
	end

	local function overlapArea(a, b)
		local w = math.min(a.X + a.W, b.X + b.W) - math.max(a.X, b.X)
		local h = math.min(a.Y + a.H, b.Y + b.H) - math.max(a.Y, b.Y)
		return if w > 0 and h > 0 then w * h else 0
	end

	local function guiOf(inst)
		local node = inst
		while node and node.ClassName ~= "ScreenGui" do
			node = node.Parent
		end
		return node
	end

	-- Free vertical bands of a list's window once pinned buttons are taken out.
	local function freeBands(top, bottom, covers)
		table.sort(covers, function(a, b)
			return a[1] < b[1]
		end)
		local bands, cursor = {}, top
		for _, c in ipairs(covers) do
			if c[1] > cursor then
				table.insert(bands, { cursor, math.min(c[1], bottom) })
			end
			cursor = math.max(cursor, c[2])
		end
		if cursor < bottom then
			table.insert(bands, { cursor, bottom })
		end
		return bands
	end

	-- Can the list be scrolled so `r` sits fully in its window, clear of the
	-- pinned buttons drawn over that window?
	local function scrollsClear(L, r, pinned)
		local scroll = r.Scroll
		local sr = L.rects[scroll]
		local direction = scroll.ScrollingDirection and scroll.ScrollingDirection.Name or "XY"
		if direction == "X" then
			return true -- sideways lists: nothing in the game pins buttons over them
		end
		local covers = {}
		for _, p in ipairs(pinned) do
			local pr = L.rects[p]
			local overlapsX = math.min(pr.VX2, r.X + r.W) - math.max(pr.VX1, r.X) > 2
			if pr.Order > sr.Order and overlapsX and pr.VY2 > sr.VY1 and pr.VY1 < sr.VY2 then
				table.insert(covers, { pr.VY1, pr.VY2 })
			end
		end
		local maxScroll = math.max(0, (sr.CanvasH or sr.H) - sr.H)
		for _, band in ipairs(freeBands(sr.VY1, sr.VY2, covers)) do
			-- r moves to r.Y - s; need band[1] <= r.Y - s and r.Y - s + r.H <= band[2].
			local lo, hi = math.max(0, r.Y + r.H - band[2]), math.min(maxScroll, r.Y - band[1])
			if lo <= hi + 1 then
				return true
			end
		end
		return false
	end

	-- Checks what's on screen now; adds problems as "where: what".
	local function audit(app, where)
		task.wait(0.35) -- let fades and pops finish
		table.insert(app.audits, where)
		local profile = app.profile
		local screen = { X = 0, Y = 0, W = profile.Viewport.X, H = profile.Viewport.Y }
		local L = GL.compute(app.gui, screen)
		local main = app.gui:FindFirstChild("CYL_Main")
		local safe = rectOf(L, main) or screen
		local function problem(text)
			table.insert(app.problems, ("[%s] %s: %s"):format(profile.Name, where, text))
		end
		-- A modal's tap-outside catcher covers everything drawn before it.
		local blockers, active = {}, {}
		local buttons = GL.buttons(L)
		for _, b in ipairs(buttons) do
			local r = rectOf(L, b)
			if r.W >= safe.W * 0.9 and r.H >= safe.H * 0.9 then
				table.insert(blockers, r.Order)
			end
		end
		for _, b in ipairs(buttons) do
			local r = rectOf(L, b)
			local behind = false
			for _, order in ipairs(blockers) do
				behind = behind or order > r.Order
			end
			local isBlocker = r.W >= safe.W * 0.9 and r.H >= safe.H * 0.9
			if not behind and not isBlocker then
				table.insert(active, b)
			end
		end
		-- A tap on a dialog's own background (its text, the gaps between its
		-- buttons) mustn't fall through to the tap-outside catcher and shut it.
		for _, b in ipairs(buttons) do
			local r = rectOf(L, b)
			-- (Overlay dialogs only: the reveal's and outcome's "tap anywhere" catchers are meant to.)
			if r.W >= safe.W * 0.9 and r.H >= safe.H * 0.9 and b.Parent and guiOf(b).Name == "CYL_Overlay" then
				for _, sibling in ipairs(b.Parent:GetChildren()) do
					local sr = sibling ~= b and rectOf(L, sibling)
					if sr and sr.Order > r.Order and sr.W < r.W * 0.98 then
						for _, point in ipairs({ { 0.5, 0.5 }, { 0.5, 0.04 }, { 0.1, 0.5 }, { 0.9, 0.5 }, { 0.5, 0.96 } }) do
							local x = sr.VX1 + (sr.VX2 - sr.VX1) * point[1]
							local y = sr.VY1 + (sr.VY2 - sr.VY1) * point[2]
							if GL.topmostAt(L, x, y) == b then
								problem(("tapping inside %s falls through to %s and closes it"):format(GL.path(sibling), GL.path(b)))
								break
							end
						end
					end
				end
			end
		end
		-- While a dialog or panel is open, nothing behind it may take a tap.
		if app.UI.IsModalOpen() or app.UI.CurrentPanel() then
			for _, b in ipairs(active) do
				if guiOf(b) == main then
					local r = rectOf(L, b)
					local cx, cy = (r.VX1 + r.VX2) / 2, (r.VY1 + r.VY2) / 2
					if r.VX2 > r.VX1 and r.VY2 > r.VY1 and GL.topmostAt(L, cx, cy) == b then
						problem(("%s can still be tapped behind the open dialog"):format(GL.path(b)))
						break
					end
				end
			end
		end
		local pinned, reachable = {}, {}
		for _, b in ipairs(active) do
			local r = rectOf(L, b)
			if not r.Scroll then
				local cx, cy = (r.VX1 + r.VX2) / 2, (r.VY1 + r.VY2) / 2
				if r.VX2 > r.VX1 and r.VY2 > r.VY1 and GL.topmostAt(L, cx, cy) == b then
					table.insert(pinned, b)
					table.insert(reachable, b)
				end
			end
		end
		for _, b in ipairs(active) do
			local r = rectOf(L, b)
			local name = GL.path(b)
			if r.Scroll then
				local sr = rectOf(L, r.Scroll)
				local direction = r.Scroll.ScrollingDirection and r.Scroll.ScrollingDirection.Name or "XY"
				if direction == "Y" and (r.X < sr.VX1 - 2 or r.X + r.W > sr.VX2 + 2) then
					problem(("%s sticks out of its list sideways (x %d–%d, list %d–%d)"):format(name, r.X, r.X + r.W, sr.VX1, sr.VX2))
				elseif direction == "X" and (r.Y < sr.VY1 - 2 or r.Y + r.H > sr.VY2 + 2) then
					problem(("%s sticks out of its list (y %d–%d, list %d–%d)"):format(name, r.Y, r.Y + r.H, sr.VY1, sr.VY2))
				end
				if sr.VY2 - sr.VY1 < r.H - 2 then
					problem(("%s is taller than the visible part of its list (%d vs %d pt)"):format(name, r.H, sr.VY2 - sr.VY1))
				elseif not scrollsClear(L, r, pinned) then
					problem(("%s can't be scrolled clear of the buttons pinned over its list"):format(name))
				else
					table.insert(reachable, b)
				end
			else
				if r.X < screen.X - 2 or r.Y < screen.Y - 2 or r.X + r.W > screen.X + screen.W + 2 or r.Y + r.H > screen.Y + screen.H + 2 then
					problem(("%s is off the screen (%d,%d %d×%d)"):format(name, r.X, r.Y, r.W, r.H))
				elseif (r.VX2 - r.VX1) * (r.VY2 - r.VY1) < r.W * r.H * 0.6 then
					problem(("%s is mostly cut off by its container"):format(name))
				end
			end
			-- Under Roblox's top-bar buttons (only possible for full-screen GUIs).
			local top = profile.Safe.Top or 0
			if r.VY1 < top - 2 and r.VY2 > 0 and (r.VX1 < 150 or r.VX2 > screen.W - 150) then
				problem(("%s is under Roblox's top bar"):format(name))
			end
			if profile.Touch then
				local side = math.min(r.W, r.H)
				if side < app.smallest then
					app.smallest, app.smallestName = side, name
				end
				if side < MIN_TOUCH - 0.5 then
					problem(("%s is too small to tap (%d×%d pt)"):format(name, r.W, r.H))
				end
			end
		end
		-- Buttons side by side shouldn't overlap (a mis-tap risk): compared on
		-- the same layer, and in the same list.
		for i = 1, #reachable do
			for j = i + 1, #reachable do
				local a, b = reachable[i], reachable[j]
				local ra, rb = rectOf(L, a), rectOf(L, b)
				if guiOf(a) == guiOf(b) and ra.Scroll == rb.Scroll and not isAncestor(a, b) and not isAncestor(b, a) then
					local area = overlapArea(ra, rb)
					if area > 0.15 * math.min(ra.W * ra.H, rb.W * rb.H) then
						problem(("%s overlaps %s"):format(GL.path(a), GL.path(b)))
					end
				end
			end
		end
		-- Walking on a touch screen: keep clear of Roblox's own controls.
		if profile.Touch and app.UI.Current() == "Explore" and not app.UI.CurrentPanel() then
			local jump, stick = touchControls(safe)
			for _, b in ipairs(pinned) do
				local r = rectOf(L, b)
				local box = { X = r.VX1, Y = r.VY1, W = r.VX2 - r.VX1, H = r.VY2 - r.VY1 }
				if overlapArea(box, jump) > 0 then
					problem(("%s is under the jump button"):format(GL.path(b)))
				end
				if overlapArea(box, stick) > 0.25 * box.W * box.H then
					problem(("%s is where the thumbstick is used"):format(GL.path(b)))
				end
			end
		end
		for _, stuck in ipairs(GL.stuckAnimations(L)) do
			problem(stuck)
		end
		return L, reachable
	end

	local function findButton(root, predicate)
		return root and H.find(root, function(d)
			return d:IsA("GuiButton") and predicate(d)
		end)
	end
	local function buttonNamed(root, name)
		return findButton(root, function(d)
			return d.Name == name
		end)
	end
	local function buttonWithText(root, text)
		return findButton(root, function(d)
			local label = d:FindFirstChild("Label")
			return label and type(label.Text) == "string" and label.Text:find(text, 1, true) ~= nil
		end)
	end
	local function click(button, wait)
		assert(button, "click: no such button")
		button.Activated:Fire()
		task.wait(wait or 0.3)
	end

	-- Back to the main menu from wherever the tour is.
	local function home(app)
		for _ = 1, 6 do
			if app.UI.IsModalOpen() and app.UI._modalCancel then
				app.UI._modalCancel()
				task.wait(0.35)
			elseif app.UI.CurrentPanel() then
				app.UI.ClosePanel()
				task.wait(0.35)
			elseif app.UI.Current() ~= "Menu" then
				app.UI.Back()
				task.wait(0.35)
			else
				return
			end
		end
	end

	-- A busy adult life, so every panel has real content to lay out.
	local function fillLife(app)
		app.DataService.Update(app.player, function(d)
			local life = d.Slots[d.ActiveSlot]
			if not life then
				return
			end
			life.Age = 34
			life.Stage = 4
			life.Money = 48250
			life.Investments = 12000
			table.insert(life.Loans, { Kind = "Mortgage", Balance = 180000, Rate = 0.04, Payment = 9000 })
			table.insert(life.Loans, { Kind = "Student", Balance = 6500, Rate = 0.03, Payment = 800 })
			life.Assets.House = true
			life.Assets.Car = true
			d.Coins = 2450
		end)
		task.wait(0.4)
	end

	local function tour(app)
		local menu = app.UI.GetRoot():FindFirstChild("Menu")
		audit(app, "menu, first visit (tutorial tip)")
		local skip = app.gui.CYL_Overlay.Root:FindFirstChild("SkipTutorial", true)
		if skip then
			click(skip)
		end
		audit(app, "menu")
		-- Play shows in full the moment the menu opens: no scrolling to find it.
		local function playShows(when)
			local profile = app.profile
			local L = GL.compute(app.gui, { X = 0, Y = 0, W = profile.Viewport.X, H = profile.Viewport.Y })
			local play = buttonNamed(menu, "Play")
			local r = play and L.rects[play]
			if not r then
				table.insert(app.problems, ("[%s] menu %s: the Play button isn't showing (on %s)"):format(profile.Name, when, tostring(app.UI.Current())))
			elseif r.VY2 - r.VY1 < (r.SY2 - r.SY1) - 1 or r.VX2 - r.VX1 < (r.SX2 - r.SX1) - 1 then
				table.insert(app.problems, ("[%s] menu %s: Play is cut off or below the screen until you scroll"):format(profile.Name, when))
			end
		end
		playShows("with no life yet")

		-- Every screen and panel the menu opens.
		for _, name in ipairs({ "Menu_Settings", "Menu_Help", "Menu_Credits", "Menu_Shop", "Menu_Inventory", "Menu_Achievements", "Menu_Leaderboards", "Menu_LifeHistory", "Menu_Profile", "Menu_Notifications", "Menu_Daily", "Menu_Friends", "Menu_NewLife" }) do
			local button = buttonNamed(menu, name)
			if button then
				click(button, 0.5)
				audit(app, name:gsub("^Menu_", "") .. " screen")
				if name == "Menu_Shop" then
					local item = findButton(app.UI.GetRoot():FindFirstChild("Shop"), function(d)
						return tostring(d.Name):find("^Item_") ~= nil
					end)
					if item then
						click(item, 0.4)
						audit(app, "shop item panel")
						app.UI.ClosePanel()
						task.wait(0.3)
					end
				elseif name == "Menu_Help" then
					local topic = findButton(app.UI.GetRoot():FindFirstChild("Help"), function(d)
						return tostring(d.Name):find("^Topic") ~= nil
					end)
					if topic then
						click(topic, 0.4)
						audit(app, "help topic")
					end
				end
				home(app)
			else
				table.insert(app.problems, ("[%s] menu: no %s button"):format(app.profile.Name, name))
			end
		end

		-- Start a life and play a decision.
		click(buttonNamed(menu, "Play"), 0.5)
		audit(app, "name entry")
		click(buttonWithText(app.UI.GetRoot():FindFirstChild("NameEntry"), "Start Life"), 0.8)
		audit(app, "decision cards")
		local game = app.UI.GetRoot():FindFirstChild("Game")
		local card = H.find(game, function(d)
			return d.ClassName == "TextButton" and d.Parent and d.Parent.Name == "Choices" and d.BackgroundTransparency < 0.4
		end)
		if card then
			click(card, 0.2)
			audit(app, "card selected (confirm bar)")
			click(card, 0.8)
			audit(app, "decision outcome")
		end

		-- HUD panels, first as a child, then with a busy adult life.
		local hud = game:FindFirstChild("HUD")
		local function panels(label)
			for _, name in ipairs({ "Stats", "People", "Lifestyle", "Money", "Future" }) do
				local button = hud and hud:FindFirstChild(name, true)
				if button and button:IsA("GuiButton") then
					click(button, 0.5)
					audit(app, name .. " panel (" .. label .. ")")
					app.UI.ClosePanel()
					task.wait(0.3)
				end
			end
		end
		panels("child")
		fillLife(app)
		audit(app, "decision screen (adult)")
		panels("adult")

		-- Walking around town.
		local explore = hud and hud:FindFirstChild("Explore", true)
		if explore and explore:IsA("GuiButton") then
			click(explore, 0.8)
			audit(app, "exploring the town")
			local map = app.UI.GetRoot():FindFirstChild("Explore") and buttonNamed(app.UI.GetRoot().Explore, "Map")
			if map then
				click(map, 0.5)
				audit(app, "town map")
				app.UI.ClosePanel()
				task.wait(0.3)
			end
		end
		home(app)
		if app.UI.Current() == "Game" then
			-- Back doesn't leave a life; the HUD's Menu button does.
			local menuButton = hud and hud:FindFirstChild("Menu", true)
			if menuButton and menuButton:IsA("GuiButton") then
				click(menuButton, 0.6)
			end
		end
		playShows("with a life in progress")

		-- A confirmation dialog (deleting a life from the slot screen).
		local slots = buttonNamed(menu, "Menu_NewLife") or buttonNamed(menu, "Menu_ContinueLife")
		if slots then
			click(slots, 0.5)
			local delete = findButton(app.UI.GetRoot(), function(d)
				return tostring(d.Name):find("Delete") ~= nil
			end)
			if delete then
				task.spawn(function()
					delete.Activated:Fire()
				end)
				task.wait(0.4)
				audit(app, "confirm dialog")
				if app.UI._modalCancel then
					app.UI._modalCancel()
				end
				task.wait(0.4)
			end
			home(app)
		end
	end

	section("Phase 11: phone, tablet, laptop and console layouts")
	-- The device tours run side by side (each has its own server and client).
	local reports, finished = {}, 0
	for i, profile in ipairs(PROFILES) do
		task.spawn(function()
			local app = boot(profile, 9100 + i)
			local okTour, err = pcall(tour, app)
			if not okTour then
				table.insert(app.problems, ("[%s] the tour stopped: %s"):format(profile.Name, tostring(err)))
			end
			for _, e in ipairs(app.client.errors) do
				table.insert(app.problems, ("[%s] client error: %s"):format(profile.Name, e))
			end
			for _, e in ipairs(app.server.errors) do
				table.insert(app.problems, ("[%s] server error: %s"):format(profile.Name, e))
			end
			reports[profile.Name] = app
			app.server.close()
			finished += 1
		end)
	end
	local deadline = os.clock() + 240
	while finished < #PROFILES and os.clock() < deadline do
		task.wait(0.1)
	end

	for _, profile in ipairs(PROFILES) do
		local app = reports[profile.Name]
		test(("%s (%d×%d): every screen fits and works"):format(profile.Name, profile.Viewport.X, profile.Viewport.Y), function()
			assert(app, "the tour didn't finish in time")
			local seen, unique = {}, {}
			for _, p in ipairs(app.problems) do
				if not seen[p] then
					seen[p] = true
					table.insert(unique, p)
				end
			end
			if #unique > 0 then
				error(#unique .. " layout problems:\n        " .. table.concat(unique, "\n        "), 0)
			end
			-- The whole tour ran: every menu screen, the decision loop, all five
			-- HUD panels twice, the town and its map, and a confirm dialog.
			local visited = {}
			for _, where in ipairs(app.audits) do
				visited[where] = true
			end
			for _, where in ipairs({ "menu", "Shop screen", "shop item panel", "help topic", "name entry", "decision cards", "card selected (confirm bar)", "decision outcome", "Money panel (adult)", "Future panel (adult)", "exploring the town", "town map", "confirm dialog" }) do
				ok(visited[where], "the tour reached: " .. where)
			end
			if profile.Touch then
				ok(app.smallest >= MIN_TOUCH, ("smallest button %s is %d pt"):format(app.smallestName, app.smallest))
			end
		end)
	end
end
