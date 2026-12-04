--[[
	Phase 11: sound. The game's own audio lives in six files (audio/*.ogg,
	made by tools/audio/make_audio.py). Two of them are "sheets" holding many
	sounds each; Shared.Data.SoundSheet says where every sound starts and
	ends. These tests check the sheets are laid out sensibly and that the
	client plays the right part of the right file at the right time: effects,
	music per screen, the reveal music, Lifeville's ambience and the busker.
	(The harness can't make a sound, so how it all sounds is for Studio.)
	Called from tests/run.luau.
]]

local fs = require("@lune/fs")
local task = require("@lune/task")

return function(H)
	local test, ok, eq, section = H.test, H.ok, H.eq, H.section
	local unit = H.new({ Quiet = true })
	local SoundSheet = unit.require("ReplicatedStorage.Shared.Data.SoundSheet")
	local SoundIds = unit.require("ReplicatedStorage.Shared.Data.SoundIds")
	local World = unit.require("ReplicatedStorage.Shared.Data.World")
	local MockDataStore = unit.require("ServerScriptService.Server.Lib.MockDataStore")

	section("Phase 11 sound: the audio files and sheets")

	test("Every sound the game plays has a place in a sheet or its own file", function()
		-- Every AudioController.Play("Name") in the client.
		local played = {}
		local function scan(dir)
			for _, entry in ipairs(fs.readDir(dir)) do
				local path = dir .. "/" .. entry
				if fs.isDir(path) then
					scan(path)
				elseif entry:match("%.luau$") then
					for name in fs.readFile(path):gmatch('AudioController%.Play%("(%w+)"%)') do
						played[name] = true
					end
				end
			end
		end
		scan("src/client")
		ok(next(played) ~= nil, "found the effects the client plays")
		for name in pairs(played) do
			ok(SoundIds[name] ~= nil, name .. " is listed in SoundIds")
			ok(SoundSheet.Sfx[name] or (SoundIds[name] or "") ~= "", name .. " is in the effects sheet (or has its own id)")
		end
		-- Every district's ambience, the night and the busker are in the ambience sheet.
		local needed = { AmbientNight = true, BuskerMusic = true }
		for _, district in ipairs(World.Districts) do
			needed[district.Ambient] = true
		end
		for key in pairs(needed) do
			ok(SoundSheet.Ambience[key], key .. " is in the ambience sheet")
			ok(SoundIds[key] ~= nil, key .. " is listed in SoundIds")
		end
		for _, key in ipairs({ "SfxSheet", "AmbienceSheet", "MenuMusic", "GameMusic", "WorldMusic", "RevealMusic" }) do
			ok(SoundIds[key] ~= nil, key .. " has a place for its id")
		end
	end)

	test("Sheet parts don't overlap, and the audio files are in the project", function()
		for sheetName, sheet in pairs(SoundSheet) do
			local parts = {}
			for key, region in pairs(sheet) do
				ok(type(region[1]) == "number" and type(region[2]) == "number" and region[2] > region[1], sheetName .. "." .. key .. " has a start before its end")
				table.insert(parts, { Key = key, Start = region[1], End = region[2] })
			end
			table.sort(parts, function(a, b)
				return a.Start < b.Start
			end)
			for i = 2, #parts do
				-- A gap of silence between parts, so a late stop can't play the next one.
				ok(parts[i].Start >= parts[i - 1].End + 0.25, ("%s: %s starts after %s ends"):format(sheetName, parts[i].Key, parts[i - 1].Key))
			end
		end
		for _, key in ipairs({ "AmbientPlaza", "AmbientNight" }) do
			local region = SoundSheet.Ambience[key]
			ok(region[2] - region[1] >= 8, key .. " is a long enough loop")
		end
		for _, file in ipairs({ "cyl_sfx", "cyl_ambience", "cyl_music_menu", "cyl_music_game", "cyl_music_world", "cyl_music_reveal" }) do
			local path = "audio/" .. file .. ".ogg"
			ok(fs.isFile(path), path .. " exists")
			if fs.isFile(path) then
				local bytes = fs.readFile(path)
				ok(bytes:sub(1, 4) == "OggS", path .. " is an Ogg file")
				ok(#bytes < 20 * 1024 * 1024, path .. " is under Roblox's 20 MB upload limit")
			end
		end
	end)

	section("Phase 11 sound: playing it")

	-- A server and one client whose SoundIds are filled in as if the six
	-- files had been uploaded.
	local IDS = {
		SfxSheet = "rbxassetid://9001",
		AmbienceSheet = "rbxassetid://9002",
		MenuMusic = "rbxassetid://9101",
		GameMusic = "rbxassetid://9102",
		WorldMusic = "rbxassetid://9103",
		RevealMusic = "rbxassetid://9104",
	}
	local store = MockDataStore.new()
	local server = H.new({
		Quiet = true,
		JobId = "audio",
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
	local serverPlayer = server.addPlayer(8101, "Listener")
	task.wait(0.05)
	local client = H.new({ Quiet = true, IsServer = false })
	client.makeLocalPlayer(8101, "Listener")
	local clientIds = client.require("ReplicatedStorage.Shared.Data.SoundIds")
	for key, id in pairs(IDS) do
		clientIds[key] = id
	end
	-- Jay the busker, standing in the Plaza (the server builds the real one).
	local world = client.env.Instance.new("Folder")
	world.Name = "World"
	world.Parent = client.workspace
	local npcs = client.env.Instance.new("Folder")
	npcs.Name = "NPCs"
	npcs.Parent = world
	local busker = client.env.Instance.new("Model")
	busker.Name = "NPC_Busker"
	busker.Parent = npcs
	local head = client.env.Instance.new("Part")
	head.Name = "Head"
	head.Parent = busker
	H.bridge(server, client, serverPlayer)
	client.run("StarterPlayerScripts.Client.Main")
	task.wait(1.3)
	local DataService = server.require("ServerScriptService.Server.Services.DataService")
	DataService.Update(serverPlayer, function(d)
		d.Tutorial.Completed = true
	end)
	local UI = client.require("StarterPlayerScripts.Client.Controllers.UIController")
	local Audio = client.require("StarterPlayerScripts.Client.Controllers.AudioController")
	local SoundService = client.game:GetService("SoundService")
	local ContentProvider = client.game:GetService("ContentProvider")
	local gui = client.game.Players.LocalPlayer.PlayerGui

	local function find(root, predicate)
		return H.find(root, predicate)
	end
	local function button(root, text: string)
		return find(root, function(d)
			local label = d:IsA("GuiButton") and d:FindFirstChild("Label")
			return label and type(label.Text) == "string" and label.Text:find(text, 1, true) ~= nil
		end)
	end
	local function screen(name: string)
		return gui.CYL_Main.Root:FindFirstChild(name)
	end
	local function click(target, wait: number?)
		assert(target, "click: no such button")
		target.Activated:Fire()
		task.wait(wait or 0.1)
	end
	local function waitFor(predicate, timeout: number?)
		local deadline = os.clock() + (timeout or 3)
		while not predicate() and os.clock() < deadline do
			task.wait(0.03)
		end
		return predicate()
	end
	local function music(): Sound?
		local playing = nil
		for _, child in ipairs(SoundService.CYL_Music:GetChildren()) do
			if child.Playing and child.Volume > 0 then
				playing = child
			end
		end
		return playing
	end
	local function near(a, b)
		return type(a) == "number" and math.abs(a - b) < 1e-6
	end

	test("The effects sheet loads early, and a click plays just the click", function()
		ok(waitFor(function()
			return table.find(ContentProvider.Preloaded, IDS.SfxSheet) ~= nil
		end), "the effects sheet was preloaded")
		click(button(screen("Menu"), "Achievements"), 0.2)
		local sound = SoundService.CYL_SFX:FindFirstChild("Click")
		ok(sound, "a Click sound")
		if sound then
			eq(sound.SoundId, IDS.SfxSheet)
			eq(sound.PlaybackRegionsEnabled, true)
			local region = SoundSheet.Sfx.Click
			ok(near(sound.PlaybackRegion.Min, region[1]) and near(sound.PlaybackRegion.Max, region[2]), "its region is the click's part")
			ok(near(sound.PlayedFrom, region[1]), "played from the click's start: " .. tostring(sound.PlayedFrom))
			ok(sound.SoundGroup == SoundService.CYL_SFX, "on the Sound effects volume")
			ok(waitFor(function()
				return not sound.Playing
			end, 1), "and stopped at the end of its part")
		end
		click(button(screen("Achievements"), "Back"), 0.3)
		eq(UI.Current(), "Menu")
	end)

	test("Each screen has its music, fading from one track to the next", function()
		ok(waitFor(function()
			local m = music()
			return m and m.SoundId == IDS.MenuMusic
		end), "menu music on the menu")
		local menuTrack = music()
		ok(menuTrack and menuTrack.Looped and menuTrack.SoundGroup == SoundService.CYL_Music, "looped, on the Music volume")
		click(button(screen("Menu"), "Play"), 0.3)
		local box = find(screen("NameEntry"), function(d)
			return d.ClassName == "TextBox"
		end)
		box.Text = "Melody"
		click(button(screen("NameEntry"), "Start Life"), 0.8)
		eq(UI.Current(), "Game")
		ok(waitFor(function()
			local m = music()
			return m and m.SoundId == IDS.GameMusic
		end), "decision music in the game")
		ok(waitFor(function()
			return menuTrack and menuTrack.Parent == nil
		end, 2), "the menu track faded out and was removed")
		eq(#SoundService.CYL_Music:GetChildren(), 1, "one track at a time")
	end)

	test("A Life Reveal plays the reveal music, then the game's music comes back", function()
		local Reveal = client.require("StarterPlayerScripts.Client.Controllers.RevealController")
		local Lib = server.require("ServerScriptService.Server.Lib.Reveal")
		local data = DataService.Get(serverPlayer)
		local entry = Lib.Final(data.Slots[data.ActiveSlot], 1)
		local result = nil
		task.spawn(function()
			result = Reveal.PlayFinal(entry, { Replay = true })
		end)
		ok(waitFor(function()
			local m = music()
			return m and m.SoundId == IDS.RevealMusic
		end), "reveal music while it plays")
		local revealGui = gui:FindFirstChild("CYL_Reveal")
		ok(waitFor(function()
			local close = revealGui:FindFirstChild("RevealMenu", true)
			if close then
				close.Activated:Fire()
				return true
			end
			local skip = revealGui:FindFirstChild("RevealSkip", true)
			if skip then
				skip.Activated:Fire()
			end
			return false
		end, 20), "the reveal can be closed")
		ok(waitFor(function()
			return result ~= nil
		end), "it finished")
		ok(waitFor(function()
			local m = music()
			return m and m.SoundId == IDS.GameMusic
		end), "back to the game's music")
	end)

	test("Lifeville: walking music, the district's ambience loop and the busker", function()
		local Explore = client.require("StarterPlayerScripts.Client.Controllers.ExploreController")
		Explore.Enter()
		task.wait(0.5)
		eq(UI.Current(), "Explore")
		ok(waitFor(function()
			local m = music()
			return m and m.SoundId == IDS.WorldMusic
		end), "exploring music")
		local Ambience = client.require("StarterPlayerScripts.Client.Controllers.AmbienceController")
		local key = nil
		ok(waitFor(function()
			key = Ambience.Current()
			return key ~= nil and SoundService:FindFirstChild(key) ~= nil
		end, 4), "an ambience loop for where you are: " .. tostring(key))
		local loop = key and SoundService:FindFirstChild(key)
		if loop then
			local region = SoundSheet.Ambience[key]
			eq(loop.SoundId, IDS.AmbienceSheet)
			ok(loop.Looped and loop.PlaybackRegionsEnabled, "looped, in its part of the sheet")
			ok(near(loop.LoopRegion.Min, region[1]) and near(loop.LoopRegion.Max, region[2]), "loops just its own part")
			ok(near(loop.PlayedFrom, region[1]), "started at its part")
			ok(loop.SoundGroup == SoundService.CYL_SFX, "on the Sound effects volume")
			-- Should Roblox's LoopRegion slip, it's put back inside its part.
			loop.TimePosition = region[2] + 2
			ok(waitFor(function()
				return near(loop.TimePosition, region[1])
			end, 1), "a loop that runs past its part is brought back")
		end
		local song = head:FindFirstChild("CYL_BuskerMusic")
		ok(song and song.Playing, "the busker is playing")
		if song then
			local region = SoundSheet.Ambience.BuskerMusic
			ok(song.SoundId == IDS.AmbienceSheet and near(song.LoopRegion.Min, region[1]) and near(song.LoopRegion.Max, region[2]), "his song from the ambience sheet")
			ok(near(song.PlayedFrom, region[1]), "starting at his song, not the start of the sheet")
			ok(song.RollOffMaxDistance == 70, "heard only near him")
		end
		-- Leaving: the ambience fades away, the busker stops, no watch is left running.
		click(button(screen("Explore"), "Next decision") or button(screen("Explore"), "Back"), 0.4)
		ok(UI.Current() ~= "Explore", "left Lifeville")
		ok(waitFor(function()
			return key == nil or SoundService:FindFirstChild(key) == nil
		end, 2), "the ambience faded out")
		ok(song and not song.Playing, "the busker stopped")
	end)

	test("The volume sliders turn the music and the effects up and down", function()
		local Settings = client.require("StarterPlayerScripts.Client.Controllers.SettingsController")
		Settings.Set("MusicVolume", 0.3)
		Settings.Set("SfxVolume", 0.2)
		task.wait(0.1)
		ok(math.abs(SoundService.CYL_Music.Volume - 0.3) < 1e-6, "music group volume follows the setting")
		ok(math.abs(SoundService.CYL_SFX.Volume - 0.2) < 1e-6, "effects group volume follows the setting")
		local errors = table.clone(client.errors)
		for _, e in ipairs(server.errors) do
			table.insert(errors, e)
		end
		eq(#errors, 0, table.concat(errors, "\n"))
	end)

	test("Before any audio is uploaded, nothing tries to play", function()
		local quiet = H.new({ Quiet = true, IsServer = false })
		quiet.makeLocalPlayer(8102, "Quiet")
		local Audio2 = quiet.require("StarterPlayerScripts.Client.Controllers.AudioController")
		local SoundService2 = quiet.game:GetService("SoundService")
		Audio2.Init()
		Audio2.Play("Click")
		Audio2.PlayMusic("MenuMusic")
		eq(#SoundService2.CYL_SFX:GetChildren(), 0, "no effect sounds")
		eq(#SoundService2.CYL_Music:GetChildren(), 0, "no music")
		eq(Audio2.Resolve("AmbientPark"), nil, "no ambience")
		ok(Audio.Resolve("Click") == IDS.SfxSheet, "(the other client, with ids, does resolve it)")
	end)
	server.close()
end
