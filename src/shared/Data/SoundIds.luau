--[[
	SoundIds  (ReplicatedStorage.Shared.Data.SoundIds)
	Audio asset ids used by AudioController and AmbienceController.

	The game's own sounds are in the audio/ folder of the project (made by
	tools/audio/make_audio.py). Upload those six files to Roblox and paste
	each one's id here, as "rbxassetid://<number>" (README.md, "Adding the
	sound", has the steps):
	  SfxSheet       audio/cyl_sfx.ogg          every short sound effect
	  AmbienceSheet  audio/cyl_ambience.ogg     Lifeville ambience + busker
	  MenuMusic      audio/cyl_music_menu.ogg
	  GameMusic      audio/cyl_music_game.ogg
	  WorldMusic     audio/cyl_music_world.ogg
	  RevealMusic    audio/cyl_music_reveal.ogg

	Every other entry can stay empty: it plays its part of a sheet (see
	SoundSheet). To use a different sound for one of them, put that sound's
	id there instead; it then wins over the sheet. Empty ids are silent, so
	the game runs fine before any audio is added.
]]

return {
	-- The two sheets (one uploaded file each, holding many sounds)
	SfxSheet = "",
	AmbienceSheet = "",
	-- UI sound effects (empty: from SfxSheet)
	Click = "",
	Select = "",
	Confirm = "",
	Locked = "",
	Positive = "",
	Negative = "",
	AgeUp = "",
	StageComplete = "",
	Notify = "",
	-- Ships with the Roblox client (the default character splash sound):
	Splash = "rbxasset://sounds/impact_water.mp3",
	-- Music (looped)
	MenuMusic = "",
	GameMusic = "",
	WorldMusic = "", -- while exploring Lifeville
	RevealMusic = "", -- during Life Reveals
	-- Ambience (looped, explore mode; empty: from AmbienceSheet): one per
	-- district type, plus night
	AmbientPlaza = "",
	AmbientSchool = "",
	AmbientPark = "",
	AmbientResidential = "",
	AmbientHospital = "",
	AmbientCity = "",
	AmbientHarbour = "",
	AmbientNight = "",
	BuskerMusic = "", -- plays near Jay the busker in the Plaza
}
