--[[
	SoundSheet  (ReplicatedStorage.Shared.Data.SoundSheet)
	Made by tools/audio/make_audio.py, so edit that rather than this file.
	Where each sound sits inside the two audio sheets, as { start, end } in
	seconds from the start of the file:
	  Sfx       short effects in audio/cyl_sfx.ogg (SoundIds.SfxSheet)
	  Ambience  looping ambience and the busker's song in
	            audio/cyl_ambience.ogg (SoundIds.AmbienceSheet)
	AudioController and AmbienceController play these parts of the sheets.
]]

return {
	Sfx = {
		Click = { 0.25, 0.31 },
		Select = { 0.81, 0.97 },
		Confirm = { 1.47, 2.27 },
		Locked = { 2.77, 3.07 },
		Positive = { 3.57, 4.57 },
		Negative = { 5.07, 5.87 },
		AgeUp = { 6.37, 7.32 },
		StageComplete = { 7.82, 10.12 },
		Notify = { 10.62, 11.42 },
	},
	Ambience = {
		AmbientPlaza = { 0.25, 12.25 },
		AmbientSchool = { 13.25, 25.25 },
		AmbientPark = { 26.25, 38.25 },
		AmbientResidential = { 39.25, 51.25 },
		AmbientHospital = { 52.25, 64.25 },
		AmbientCity = { 65.25, 77.25 },
		AmbientHarbour = { 78.25, 90.25 },
		AmbientNight = { 91.25, 103.25 },
		BuskerMusic = { 104.25, 124.25 },
	},
}
