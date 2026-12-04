--[[
	AudioController  (StarterPlayerScripts.Client.Controllers.AudioController)
	Creates the Music and SFX SoundGroups (driven by the volume settings),
	plays UI sound effects, switches background music per screen with a short
	crossfade, and plays the reveal music while a Life Reveal is showing.

	Where each sound comes from (Shared.Data.SoundIds):
	  • its own id, if you set one (e.g. Click = "rbxassetid://123"), or
	  • its part of a sheet: all the short effects live in one uploaded file
	    (SfxSheet) and the ambience in another (AmbienceSheet). Shared.Data.
	    SoundSheet says where each sound starts and ends in its sheet.
	Empty ids are skipped, so the game runs (silently) before audio is added.

	Used by every controller that calls AudioController.Play(name), by
	AmbienceController (NewSound, StartLoop) and by RevealController
	(SetMusicOverride).
]]

local ContentProvider = game:GetService("ContentProvider")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local SoundIds = require(Shared.Data.SoundIds)
local SoundSheet = require(Shared.Data.SoundSheet)
local UILib = script.Parent.Parent:WaitForChild("UILib")
local Components = require(UILib.Components)
local Anim = require(UILib.Anim)

local AudioController = {}
AudioController.Priority = 2
AudioController.MusicVolume = 0.5 -- each track's own volume; the Music setting scales the group

local musicGroup: SoundGroup
local sfxGroup: SoundGroup
local sfxCache: { [string]: Sound | false } = {}
local playTokens: { [string]: number } = {}
local currentMusic: Sound? = nil
local currentMusicName: string? = nil
local screenTrack: string? = nil
local overrideTrack: string? = nil

local MUSIC_FOR_SCREEN = {
	Menu = "MenuMusic",
	SlotSelect = "MenuMusic",
	NameEntry = "MenuMusic",
	Settings = nil, -- keep whatever is playing
	Credits = "MenuMusic",
	Game = "GameMusic",
	Explore = "WorldMusic",
}

local function hasId(id): boolean
	return type(id) == "string" and id ~= ""
end

-- Where a sound comes from: its own id, or the sheet's id and { start, end }.
function AudioController.Resolve(name: string): (string?, { number }?)
	if hasId(SoundIds[name]) then
		return SoundIds[name], nil
	end
	local sfx = SoundSheet.Sfx[name]
	if sfx and hasId(SoundIds.SfxSheet) then
		return SoundIds.SfxSheet, sfx
	end
	local ambience = SoundSheet.Ambience[name]
	if ambience and hasId(SoundIds.AmbienceSheet) then
		return SoundIds.AmbienceSheet, ambience
	end
	return nil, nil
end

-- A new, unparented Sound for `name`, or nil while it has no audio. A sound
-- inside a sheet plays (and loops) only its own part of the file.
function AudioController.NewSound(name: string, looped: boolean): Sound?
	local id, region = AudioController.Resolve(name)
	if not id then
		return nil
	end
	local sound = Instance.new("Sound")
	sound.Name = name
	sound.SoundId = id
	sound.Looped = looped
	if region then
		sound.PlaybackRegionsEnabled = true
		sound.PlaybackRegion = NumberRange.new(region[1], region[2])
		sound.LoopRegion = NumberRange.new(region[1], region[2])
		sound:SetAttribute("RegionStart", region[1])
		sound:SetAttribute("RegionEnd", region[2])
	end
	return sound
end

-- Plays a sound from the start of its part. It stops it first, because
-- Play() on a sound that is already playing can ignore the region's start.
-- A sheet sound that hasn't loaded yet is skipped (it would start from the
-- very beginning of the sheet).
function AudioController.PlayFromStart(sound: Sound): boolean
	local start = sound:GetAttribute("RegionStart")
	if type(start) == "number" and not sound.IsLoaded then
		return false
	end
	sound:Stop()
	sound.TimePosition = if type(start) == "number" then start else 0
	sound:Play()
	return true
end

-- Starts a looping sound once it has loaded and, for a sheet, keeps it
-- inside its part in case LoopRegion slips. The watch ends when the sound
-- stops, is destroyed or is started again.
function AudioController.StartLoop(sound: Sound)
	local token = (tonumber(sound:GetAttribute("LoopToken")) or 0) + 1
	sound:SetAttribute("LoopToken", token)
	local function current(): boolean
		return sound.Parent ~= nil and sound:GetAttribute("LoopToken") == token
	end
	task.spawn(function()
		local deadline = os.clock() + 30
		while not sound.IsLoaded and current() and os.clock() < deadline do
			task.wait(0.1)
		end
		if not current() or not AudioController.PlayFromStart(sound) then
			return
		end
		local start, stop = sound:GetAttribute("RegionStart"), sound:GetAttribute("RegionEnd")
		if type(start) ~= "number" or type(stop) ~= "number" then
			return
		end
		while current() and sound.Playing do
			task.wait(0.25)
			if current() and sound.Playing and (sound.TimePosition >= stop - 0.01 or sound.TimePosition < start - 0.3) then
				sound.TimePosition = start
			end
		end
	end)
end

local function sfxSound(name: string): Sound?
	local cached = sfxCache[name]
	if cached == nil then
		local sound = AudioController.NewSound(name, false)
		if sound then
			sound.SoundGroup = sfxGroup
			sound.Parent = sfxGroup
		end
		cached = sound or false
		sfxCache[name] = cached
	end
	return cached or nil
end

function AudioController.Play(name: string)
	local sound = sfxSound(name)
	if not sound or not AudioController.PlayFromStart(sound) then
		return
	end
	local start, stop = sound:GetAttribute("RegionStart"), sound:GetAttribute("RegionEnd")
	if type(start) == "number" and type(stop) == "number" then
		-- Stop at the end of its part even if the region were ignored.
		local token = (playTokens[name] or 0) + 1
		playTokens[name] = token
		task.delay(stop - start + 0.05, function()
			if playTokens[name] == token then
				sound:Stop()
			end
		end)
	end
end

local function fadeOut(sound: Sound)
	Anim.Tween(sound, { Volume = 0 }, 0.8, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
	task.delay(0.9, function()
		sound:Stop()
		sound:Destroy()
	end)
end

-- Switches the background music (nil: silence), fading between tracks.
function AudioController.PlayMusic(name: string?)
	if name == currentMusicName then
		return
	end
	currentMusicName = name
	if currentMusic then
		fadeOut(currentMusic)
		currentMusic = nil
	end
	local sound = name and AudioController.NewSound(name, true)
	if sound then
		sound.Volume = 0
		sound.SoundGroup = musicGroup
		sound.Parent = musicGroup
		sound:Play()
		Anim.Tween(sound, { Volume = AudioController.MusicVolume }, 1, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
		currentMusic = sound
	end
end

function AudioController.CurrentMusic(): string?
	return currentMusicName
end

-- While set (during a Life Reveal), this track plays instead of the
-- screen's music; clearing it goes back to the screen's music.
function AudioController.SetMusicOverride(name: string?)
	overrideTrack = name
	AudioController.PlayMusic(overrideTrack or screenTrack)
end

function AudioController.SetVolumes(music: number, sfx: number)
	musicGroup.Volume = math.clamp(music, 0, 1)
	sfxGroup.Volume = math.clamp(sfx, 0, 1)
end

-- Loads the effects sheet early, so the first clicks already have sound.
local function preload()
	local sounds = {}
	for name in pairs(SoundSheet.Sfx) do
		local sound = sfxSound(name)
		if sound then
			table.insert(sounds, sound)
		end
	end
	if #sounds > 0 then
		local ok, err = pcall(function()
			ContentProvider:PreloadAsync(sounds)
		end)
		if not ok then
			warn("[Audio] couldn't preload the sound effects: " .. tostring(err))
		end
	end
end

function AudioController.Init()
	musicGroup = Instance.new("SoundGroup")
	musicGroup.Name = "CYL_Music"
	musicGroup.Parent = SoundService
	sfxGroup = Instance.new("SoundGroup")
	sfxGroup.Name = "CYL_SFX"
	sfxGroup.Parent = SoundService
	Components.OnClickSound = function()
		AudioController.Play("Click")
	end
end

function AudioController.Start()
	task.spawn(preload)
	local UIController = require(script.Parent.UIController)
	UIController.ScreenChanged:Connect(function(screen)
		local track = MUSIC_FOR_SCREEN[screen]
		if track then
			screenTrack = track
			AudioController.PlayMusic(overrideTrack or screenTrack)
		end
	end)
end

return AudioController
