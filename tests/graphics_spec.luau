--[[
	Phase 11 performance tests for the 3D town on phones and slow computers:
	how Auto graphics picks Low or High, what Low turns off, people animating
	only near the camera, and smaller costs (how far signs are drawn, the
	sea, leaderboard caches). Called from tests/run.luau.
]]

local task = require("@lune/task")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section
	local MockDataStore = H.new({ Quiet = true }).require("ServerScriptService.Server.Lib.MockDataStore")
	local V3 = H.Datatypes.Vector3.new
	local CF = H.Datatypes.CFrame.new
	local Enum = H.Enum

	local function newServer(jobId: string, extra)
		local store = MockDataStore.new()
		local options = {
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
		}
		for key, value in pairs(extra or {}) do
			options[key] = value
		end
		local server = H.new(options)
		server.run("ServerScriptService.Server.Main")
		return server
	end

	-- A client with the town replicated to it, playing a new life.
	local function bootTown(server, userId: number, name: string, options)
		options = options or {}
		local serverPlayer = server.addPlayer(userId, name)
		task.wait(0.05)
		local client = H.new({ Quiet = true, IsServer = false, Touch = options.Touch, SavedQuality = options.SavedQuality })
		client.makeLocalPlayer(userId, name)
		H.bridge(server, client, serverPlayer)
		client.run("StarterPlayerScripts.Client.Main")
		task.wait(1.3)
		H.replicate(server, client, "World") -- stand-in for Roblox replication
		local function controller(controllerName: string)
			return client.require("StarterPlayerScripts.Client.Controllers." .. controllerName)
		end
		local app = {
			server = server,
			client = client,
			player = serverPlayer,
			gui = client.game.Players.LocalPlayer.PlayerGui,
			UI = controller("UIController"),
			Graphics = controller("GraphicsController"),
			Settings = controller("SettingsController"),
			DayNight = controller("DayNightController"),
			NPCAnim = controller("NPCAnimController"),
			Notifications = controller("NotificationController"),
			DataService = server.require("ServerScriptService.Server.Services.DataService"),
			tags = client.CollectionService,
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
		function app.explore()
			app.click(app.button(app.screen("Menu"), "Play"), 0.3)
			app.click(app.button(app.screen("NameEntry"), "Start Life"), 0.8)
			app.click(app.screen("Game").HUD:FindFirstChild("Explore", true), 0.4)
			assert(app.UI.Current() == "Explore", "exploring")
		end
		-- Moves the shared clock (seconds added to the real time).
		app.timeOffset = 0
		function app.setTimeOffset(offset: number)
			app.timeOffset = offset
			client.setServerTimeOffset(offset)
		end
		-- The first offset from now that makes `predicate(clockTime)` true.
		function app.offsetWhen(predicate): number
			local World = client.require("ReplicatedStorage.Shared.Data.World")
			local base = client.workspace:GetServerTimeNow() - app.timeOffset
			local offset = 0
			while not predicate(World.ClockTimeAt(base + offset)) do
				offset += World.DayLengthSeconds / 480
				assert(offset < World.DayLengthSeconds * 2, "offsetWhen: never")
			end
			return offset
		end
		-- Sets the shared clock to an hour of the town's day.
		function app.setHour(hour: number)
			app.setTimeOffset(app.offsetWhen(function(clock)
				return math.abs(clock - hour) < 0.1
			end))
			app.DayNight.Step()
			task.wait(0.3) -- dusk and dawn are spread over a few frames
		end
		-- How many of the parts with `tag` pass `check`, and the first that doesn't.
		function app.count(tag: string, check)
			local n, bad = 0, nil
			for _, inst in ipairs(app.tags:GetTagged(tag)) do
				n += 1
				if not check(inst) and bad == nil then
					bad = inst
				end
			end
			return n, bad
		end
		function app.noErrors()
			local all = {}
			for _, e in ipairs(client.errors) do
				table.insert(all, "client: " .. e)
			end
			for _, e in ipairs(server.errors) do
				table.insert(all, "server: " .. e)
			end
			return #all == 0, table.concat(all, "\n")
		end
		return app
	end

	-- ==================================================================
	section("Phase 11 performance: Auto graphics")

	test("Auto follows the player's own Roblox graphics level, then the kind of device", function()
		local function autoWith(options)
			local client = H.new({ Quiet = true, IsServer = false, Touch = options.Touch, SavedQuality = options.SavedQuality })
			local Graphics = client.require("StarterPlayerScripts.Client.Controllers.GraphicsController")
			return Graphics.Resolve("Auto"), Graphics
		end
		eq((autoWith({ SavedQuality = "QualityLevel2" })), "Low", "Roblox graphics set low by hand → Low")
		eq((autoWith({ SavedQuality = "QualityLevel3" })), "Low")
		eq((autoWith({ SavedQuality = "QualityLevel4" })), "High")
		eq((autoWith({ SavedQuality = "QualityLevel8", Touch = true })), "High", "a phone its player set to high quality → High")
		eq((autoWith({ Touch = true })), "Low", "Roblox picking automatically: a phone → Low")
		eq((autoWith({})), "High", "Roblox picking automatically: a computer → High")
		local _, Graphics = autoWith({ SavedQuality = "QualityLevel1" })
		eq(Graphics.Resolve("High"), "High", "choosing High in Settings always wins")
		eq(Graphics.Resolve("Low"), "Low")
		eq(Graphics.SavedQualityLevel(), 1)
	end)

	local autoServer = newServer("gfx-auto")

	test("On a slow computer Auto switches to Low once while exploring, and says so", function()
		local app = bootTown(autoServer, 9301, "Slow")
		local G = app.Graphics
		G.SampleSeconds, G.SampleWarmup = 1, 0.2
		ok(not G.IsLow(), "a computer starts on High")
		for _ = 1, 60 do
			G.SampleFrame(1 / 15)
		end
		eq(G.AutoCheck().Checked, false, "frames behind a menu don't count: menus are cheap to draw")
		app.explore()
		for _ = 1, 6 do
			G.SampleFrame(1 / 15) -- the first moments (still loading) are skipped
		end
		G.SampleFrame(3) -- a long hitch (loading, the app in the background) is ignored
		for _ = 1, 30 do
			G.SampleFrame(1 / 15)
		end
		local check = G.AutoCheck()
		ok(check.Checked and check.Slow, "measured as slow")
		ok(check.AverageFrameTime and math.abs(check.AverageFrameTime - 1 / 15) < 0.001, "the average ignores the hitch")
		ok(G.IsLow(), "switched to Low")
		eq(app.client.game.Lighting.GlobalShadows, false, "shadows off")
		local told = 0
		for _, n in ipairs(app.Notifications.History()) do
			if n.Title == "Graphics set to Low" then
				told += 1
			end
		end
		eq(told, 1, "the player is told why")
		for _ = 1, 60 do
			G.SampleFrame(1 / 15)
		end
		task.wait(1.2) -- settings save after a pause
		eq(app.DataService.Get(app.player).Settings.Graphics, "Auto", "the saved choice is still Auto")
		-- Settings shows what Auto picked.
		app.click(app.screen("Explore"):FindFirstChild("Menu", true), 0.3)
		app.click(app.button(app.screen("Menu"), "Settings"), 0.3)
		local row = app.screen("Settings"):FindFirstChild("Graphics", true)
		ok(row and H.find(row, function(d)
			return d.Name == "Value" and d.Text == "Auto · Low"
		end), "Settings says Auto is using Low")
		-- Picking High by hand wins, and Auto doesn't check again.
		app.Settings.Set("Graphics", "High")
		ok(not G.IsLow(), "High when chosen")
		app.Settings.Set("Graphics", "Auto")
		ok(G.IsLow(), "Auto remembers this device is slow")
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	test("A fast computer stays on High; choosing High by hand is never changed", function()
		local fast = bootTown(autoServer, 9302, "Fast")
		fast.Graphics.SampleSeconds, fast.Graphics.SampleWarmup = 1, 0.2
		fast.explore()
		for _ = 1, 90 do
			fast.Graphics.SampleFrame(1 / 60)
		end
		local check = fast.Graphics.AutoCheck()
		ok(check.Checked and not check.Slow, "measured as fast")
		ok(not fast.Graphics.IsLow(), "still High")
		local picky = bootTown(autoServer, 9303, "Picky")
		picky.Graphics.SampleSeconds, picky.Graphics.SampleWarmup = 1, 0.2
		picky.Settings.Set("Graphics", "High")
		picky.explore()
		for _ = 1, 60 do
			picky.Graphics.SampleFrame(1 / 15)
		end
		eq(picky.Graphics.AutoCheck().Checked, false, "no check when the player picked High")
		ok(not picky.Graphics.IsLow(), "still High")
	end)
	autoServer.close()

	-- ==================================================================
	section("Phase 11 performance: what Low graphics turns off in town")
	local townServer = newServer("gfx-town")
	local app = bootTown(townServer, 9310, "Kit")
	app.explore()
	local Glass, Neon, Plastic = Enum.Material.Glass, Enum.Material.Neon, Enum.Material.SmoothPlastic

	test("Low: solid windows and doors, no ceiling lights or particles, plain lock walls; High brings them back", function()
		app.setHour(13)
		local windows, bad = app.count("CYL_Window", function(w)
			return w.Material == Glass and w.Transparency > 0
		end)
		ok(windows > 100 and bad == nil, ("High: %d see-through glass windows by day"):format(windows))
		app.Settings.Set("Graphics", "Low")
		task.wait(0.4)
		ok(app.Graphics.IsLow(), "Low")
		windows, bad = app.count("CYL_Window", function(w)
			return w.Transparency == 0 and w.Material == Plastic
		end)
		ok(windows > 100 and bad == nil, "Low: solid windows")
		local doors
		doors, bad = app.count("CYL_Door", function(d)
			return d.Transparency == 0 and d.Material == Plastic
		end)
		ok(doors > 20 and bad == nil, ("Low: %d solid door panels"):format(doors))
		local ceilings
		ceilings, bad = app.count("CYL_CeilingLight", function(p)
			local light = p:FindFirstChildOfClass("PointLight")
			return light ~= nil and light.Enabled == false
		end)
		ok(ceilings >= 20 and bad == nil, ("Low: %d ceiling lights cast no light"):format(ceilings))
		local particles
		particles, bad = app.count("CYL_Particles", function(e)
			return e.Enabled == false
		end)
		ok(particles >= 1 and bad == nil, "Low: the fountain spray is off")
		local stars
		stars, bad = app.count("CYL_Star", function(s)
			local sparkle = s:FindFirstChildOfClass("ParticleEmitter")
			return sparkle ~= nil and sparkle.Enabled == false
		end)
		ok(stars >= 10 and bad == nil, "Low: no star sparkles")
		local walls, shown = 0, 0
		walls, bad = app.count("CYL_Lock", function(w)
			if w.Transparency < 1 then
				shown += 1
			end
			return w.Material == Plastic
		end)
		ok(walls > 0 and shown > 0 and bad == nil, "Low: a child's lock walls use a plain material")
		app.setHour(22)
		windows, bad = app.count("CYL_Window", function(w)
			return w.Material == Neon and w.Transparency == 0
		end)
		ok(bad == nil, "Low at night: lit windows are solid too")
		local lamps
		lamps, bad = app.count("CYL_Lamp", function(l)
			return l.Material == Neon and l.Light.Enabled == false
		end)
		ok(lamps > 10 and bad == nil, "Low at night: lamps glow without casting light")

		app.Settings.Set("Graphics", "High")
		task.wait(0.4)
		_, bad = app.count("CYL_Lamp", function(l)
			return l.Light.Enabled == true
		end)
		ok(bad == nil, "High at night: lamps light the street")
		_, bad = app.count("CYL_CeilingLight", function(p)
			return p:FindFirstChildOfClass("PointLight").Enabled == true
		end)
		ok(bad == nil, "High: ceiling lights back on")
		_, bad = app.count("CYL_Particles", function(e)
			return e.Enabled == true
		end)
		ok(bad == nil, "High: the fountain sprays")
		_, bad = app.count("CYL_Star", function(s)
			return s:FindFirstChildOfClass("ParticleEmitter").Enabled == true
		end)
		ok(bad == nil, "High: stars sparkle (none found yet)")
		_, bad = app.count("CYL_Door", function(d)
			return d.Material == Glass and math.abs(d.Transparency - 0.35) < 1e-6
		end)
		ok(bad == nil, "High: glass doors")
		_, bad = app.count("CYL_Lock", function(w)
			return w.Material == Enum.Material.ForceField
		end)
		ok(bad == nil, "High: shimmering lock walls")
		app.setHour(13)
		_, bad = app.count("CYL_Window", function(w)
			return w.Material == Glass and math.abs(w.Transparency - 0.2) < 1e-6
		end)
		ok(bad == nil, "High by day: windows are glass again, as built")
	end)

	test("Low moves the sky every 10 seconds; dusk changes a few parts per frame", function()
		app.Settings.Set("Graphics", "Low")
		eq(app.DayNight.CurrentInterval(), 10)
		app.Settings.Set("Graphics", "High")
		eq(app.DayNight.CurrentInterval(), 1)
		task.wait(0.4)
		local before = app.DayNight.ChunkSize
		app.DayNight.ChunkSize = 40
		app.setHour(13)
		local function lit(): (number, number)
			local n, total = 0, 0
			for _, tag in ipairs({ "CYL_Lamp", "CYL_Window" }) do
				for _, part in ipairs(app.tags:GetTagged(tag)) do
					total += 1
					if part.Material == Neon then
						n += 1
					end
				end
			end
			return n, total
		end
		eq((lit()), 0, "nothing lit by day")
		local World = app.client.require("ReplicatedStorage.Shared.Data.World")
		app.setTimeOffset(app.offsetWhen(World.IsNight))
		app.DayNight.Step()
		local first, total = lit()
		ok(first > 0 and first <= 40, ("dusk: %d of %d parts in the first frame"):format(first, total))
		task.wait(0.5)
		eq((lit()), total, "all lit a few frames later")
		app.DayNight.ChunkSize = before
		app.setHour(13)
	end)

	test("People animate only near the camera; on Low only walkers walk; nobody behind a menu", function()
		local world = app.client.workspace.World
		local function rig(id: string)
			return world.NPCs:FindFirstChild("NPC_" .. id)
		end
		local camera = app.client.workspace.CurrentCamera
		local function lookAt(model)
			camera.CFrame = CF(model.HumanoidRootPart.Position + V3(0, 5, 12))
		end
		local NPCAnim = app.NPCAnim
		NPCAnim.GestureGap = { 0, 0 }
		local mayor, busker, butler = rig("Mayor"), rig("Busker"), rig("Butler")
		ok(mayor and busker and butler, "rigs replicated")
		camera.CFrame = CF(V3(0, 2000, 0)) -- far from everyone
		NPCAnim.Step(0.5)
		eq(NPCAnim.Animating(), 0, "nobody near the camera, nobody animating")
		lookAt(mayor)
		NPCAnim.Step(0.5)
		ok(NPCAnim.Playing(mayor).Idle, "the Mayor idles")
		ok(NPCAnim.Playing(mayor).Wave, "and waves now and then (here: straight away)")
		eq(next(NPCAnim.Playing(butler)), nil, "someone across town doesn't animate")
		local total = #app.tags:GetTagged("CYL_NPCRig")
		local animating = NPCAnim.Animating()
		ok(animating > 0 and animating < total / 2, ("%d of %d people animating"):format(animating, total))
		lookAt(busker)
		NPCAnim.Step(0.5)
		ok(NPCAnim.Playing(busker).Idle and NPCAnim.Playing(busker).Dance, "the busker dances")
		-- A walker walks while moving and stops when they stop.
		local walkerId = app.client.require("ReplicatedStorage.Shared.Data.World").WalkLoops[1].Walker
		local walker = rig(walkerId)
		local root = walker.HumanoidRootPart
		lookAt(walker)
		NPCAnim.Step(0.5)
		root.CFrame = root.CFrame + V3(3, 0, 0)
		NPCAnim.Step(0.5)
		ok(NPCAnim.Playing(walker).Walk, "a walker walks while moving")
		NPCAnim.Step(0.5)
		ok(not NPCAnim.Playing(walker).Walk, "and stops walking when they stop")
		-- Low: people stand still, walkers still walk.
		app.Settings.Set("Graphics", "Low")
		task.wait(0.1)
		lookAt(mayor)
		NPCAnim.Step(0.5)
		eq(next(NPCAnim.Playing(mayor)), nil, "Low: the Mayor stands still")
		lookAt(walker)
		NPCAnim.Step(0.5)
		root.CFrame = root.CFrame + V3(3, 0, 0)
		NPCAnim.Step(0.5)
		local playing = NPCAnim.Playing(walker)
		ok(playing.Walk and not playing.Idle, "Low: a walker only walks")
		app.Settings.Set("Graphics", "High")
		-- Behind a menu nobody animates.
		app.click(app.screen("Explore"):FindFirstChild("Menu", true), 0.3)
		eq(app.UI.Current(), "Menu")
		NPCAnim.Step(0.5)
		eq(NPCAnim.Animating(), 0, "nobody animates behind the menu")
		-- The server never animates anyone (each device does its own).
		local playingOnServer = 0
		for _, model in ipairs(townServer.CollectionService:GetTagged("CYL_NPCRig")) do
			local animator = model:FindFirstChildOfClass("Humanoid"):FindFirstChildOfClass("Animator")
			playingOnServer += #animator:GetPlayingAnimationTracks()
		end
		eq(playingOnServer, 0, "no animations played on the server")
		local good, errors = app.noErrors()
		ok(good, errors)
	end)

	-- ==================================================================
	section("Phase 11 performance: smaller costs")

	test("Signs aren't drawn from across town", function()
		local count, bad = 0, nil
		for _, d in ipairs(townServer.workspace.World:GetDescendants()) do
			if d.ClassName == "SurfaceGui" then
				count += 1
				if not (d.MaxDistance and d.MaxDistance > 0 and d.MaxDistance <= 200) then
					bad = d:GetFullName()
				end
			end
		end
		ok(count > 20 and bad == nil, ("%d signs, each drawn within 200 studs (%s)"):format(count, tostring(bad)))
		local labels = 0
		for _, wall in ipairs(app.tags:GetTagged("CYL_Lock")) do
			for _, gui in ipairs(wall:GetChildren()) do
				if gui.ClassName == "SurfaceGui" then
					labels += 1
					eq(gui.MaxDistance, 160, "lock-wall sign")
				end
			end
		end
		ok(labels > 0, "lock walls have signs")
	end)

	test("The sea fills the water round the island, not the space under it", function()
		local Town = townServer.require("ServerScriptService.Server.World.Town")
		local blocks = Town.SeaBlocks()
		local L, S, bay = Town.LandHalf, Town.SeaHalf, Town.BayCorner
		local function onLand(x: number, z: number): boolean
			return math.abs(x) < L and math.abs(z) < L and not (x > bay and z > bay)
		end
		local function blocksAt(x: number, z: number): number
			local n = 0
			for _, b in ipairs(blocks) do
				if math.abs(x - b.Centre.X) < b.Size.X / 2 and math.abs(z - b.Centre.Z) < b.Size.Z / 2 then
					n += 1
				end
			end
			return n
		end
		local wrong = 0
		for x = -S + 5, S - 5, 10 do
			for z = -S + 5, S - 5, 10 do
				local n = blocksAt(x, z)
				if (onLand(x, z) and n ~= 0) or (not onLand(x, z) and n ~= 1) then
					wrong += 1
				end
			end
		end
		eq(wrong, 0, "every point of sea is in exactly one block, and none is under the land")
		for _, b in ipairs(blocks) do
			ok(math.abs(b.Centre.Y - b.Size.Y / 2 - Town.SeaFloor) < 1e-6 and math.abs(b.Centre.Y + b.Size.Y / 2 - Town.WaterTop) < 1e-6, "from the sea floor to the surface")
		end
		local area = 0
		for _, b in ipairs(blocks) do
			area += b.Size.X * b.Size.Z
		end
		ok(area < 0.65 * (2 * S) ^ 2, ("%.0f%% of the old single block"):format(area / (2 * S) ^ 2 * 100))
		eq(#townServer.terrainFills, #blocks, "the town fills exactly these blocks")
		for _, fill in ipairs(townServer.terrainFills) do
			eq(fill.Material, Enum.Material.Water)
		end
	end)
	townServer.close()

	test("Leaderboard caches stay bounded on a long-running server", function()
		local friends = {}
		for i = 1, 30 do
			table.insert(friends, { Id = 70000 + i, Username = "f" .. i, DisplayName = "Friend " .. i })
		end
		local server = newServer("gfx-boards", { Friends = { [9401] = friends } })
		local Boards = server.require("ServerScriptService.Server.Services.LeaderboardService")
		local DS = server.require("ServerScriptService.Server.Services.DataService")
		Boards.CacheLimit = 10
		local player = server.addPlayer(9401, "Popular")
		local started = os.clock()
		while not DS.IsLoaded(player) and os.clock() - started < 2 do
			task.wait(0.02)
		end
		local entries = Boards.Friends(player, "LivesCompleted")
		ok(type(entries) == "table" and #entries >= 1, "the board still works")
		local names, values = Boards.CacheSizes()
		ok(names > 0 and names <= 10, ("%d names cached (limit 10)"):format(names))
		ok(values > 0 and values <= 10, ("%d friends' scores cached (limit 10)"):format(values))
		Boards.Friends(player, "Achievements")
		names, values = Boards.CacheSizes()
		ok(names <= 10 and values <= 10, "still within the limit after another board")
		eq(#server.errors, 0, table.concat(server.errors, "\n"))
		server.close()
	end)
end
