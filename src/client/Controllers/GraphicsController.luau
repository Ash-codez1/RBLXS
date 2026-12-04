--[[
	GraphicsController  (StarterPlayerScripts.Client.Controllers.GraphicsController)
	Applies the Graphics setting (Auto / Low / High) on this client only.
	Roblox doesn't let games change the engine's quality level, so this
	controls what the game itself adds. Low turns off:
	  • shadows and post-processing effects (Bloom, SunRays, DepthOfField, Blur);
	  • decorative particles (anything tagged CYL_Particles, e.g. the fountain)
	    and decorative UI motion.
	Other systems read GraphicsController.IsLow() and listen to Changed:
	traffic (fewer cars), DayNight (no lamp or ceiling light glow casting
	light, solid windows, a slower sky clock), Doors (solid panels), Gates
	(plain lock walls), Collectibles (no sparkles) and NPCAnim (people stand
	still; walkers only walk, closer to the camera).

	Auto picks for this device:
	  1. the player's own Roblox graphics level (Esc menu → Settings → Graphics
	     Quality) when they've set it by hand: AutoLowLevel or below → Low;
	  2. otherwise Low on touch-only devices (phones/tablets), High elsewhere;
	  3. then, on High, it watches the frame time for SampleSeconds while the
	     3D town is on screen. If frames take longer than SlowFrameTime on
	     average, it switches to Low once and tells the player.
	Choosing Low or High in Settings always wins.
]]

local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Signal = require(ReplicatedStorage:WaitForChild("Shared").Util.Signal)

local GraphicsController = {}
GraphicsController.Priority = 3
GraphicsController.Changed = Signal.new() -- (resolvedMode: "Low" | "High")

GraphicsController.AutoLowLevel = 3 -- Roblox graphics level (1–10) at or below which Auto means Low
GraphicsController.SlowFrameTime = 1 / 40 -- average seconds per frame that counts as struggling
GraphicsController.SampleSeconds = 10 -- how long Auto watches the frame time
GraphicsController.SampleWarmup = 2 -- seconds of 3D view ignored first (things still loading)

local setting = "Auto"
local resolved = "High"
local originalShadows = nil
local slow = false -- Auto measured this device as too slow for High
local checked = false -- the frame-time check has finished
local warmup, sampled, frames = 0, 0, 0
local lastAverage: number? = nil
local UIController = nil -- required on first use (it requires this module)

-- The player's Roblox graphics level (1–10), or nil if Roblox picks it (Automatic).
function GraphicsController.SavedQualityLevel(): number?
	local ok, level = pcall(function()
		return UserSettings():GetService("UserGameSettings").SavedQualityLevel
	end)
	if not ok or level == nil then
		return nil
	end
	return tonumber(string.match(tostring(level.Name), "^QualityLevel(%d+)$"))
end

function GraphicsController.Resolve(mode: string): string
	if mode == "Low" or mode == "High" then
		return mode
	end
	if slow then
		return "Low"
	end
	local level = GraphicsController.SavedQualityLevel()
	if level then
		return if level <= GraphicsController.AutoLowLevel then "Low" else "High"
	end
	local touchOnly = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled and not UserInputService.GamepadEnabled
	return if touchOnly then "Low" else "High"
end

local function applyParticles(emitter: Instance)
	if emitter:IsA("ParticleEmitter") then
		emitter.Enabled = resolved ~= "Low"
	end
end

function GraphicsController.Apply(mode: string)
	setting = if mode == "Low" or mode == "High" then mode else "Auto"
	resolved = GraphicsController.Resolve(setting)
	local low = resolved == "Low"
	if originalShadows == nil then
		originalShadows = Lighting.GlobalShadows
	end
	Lighting.GlobalShadows = if low then false else originalShadows
	for _, effect in ipairs(Lighting:GetChildren()) do
		if effect:IsA("PostEffect") and not effect:IsA("ColorCorrectionEffect") then
			effect.Enabled = not low
		end
	end
	for _, emitter in ipairs(CollectionService:GetTagged("CYL_Particles")) do
		applyParticles(emitter)
	end
	UIController = UIController or require(script.Parent.UIController)
	UIController.SetDecorations(not low)
	GraphicsController.Changed:Fire(resolved)
end

function GraphicsController.IsLow(): boolean
	return resolved == "Low"
end

-- One frame of the Auto check (called every Heartbeat until it decides).
function GraphicsController.SampleFrame(dt: number)
	if checked or setting ~= "Auto" or resolved ~= "High" then
		return
	end
	UIController = UIController or require(script.Parent.UIController)
	if not UIController.WorldVisible() or dt <= 0 or dt > 0.5 then
		return -- menus are cheap to draw; a long hitch is loading or the app in the background
	end
	if warmup < GraphicsController.SampleWarmup then
		warmup += dt
		return
	end
	sampled += dt
	frames += 1
	if sampled < GraphicsController.SampleSeconds then
		return
	end
	checked = true
	lastAverage = sampled / frames
	if lastAverage > GraphicsController.SlowFrameTime then
		slow = true
		GraphicsController.Apply("Auto")
		local NotificationController = require(script.Parent.NotificationController)
		NotificationController.Notify({
			Title = "Graphics set to Low",
			Text = "The game was running slowly, so Auto graphics switched to Low. You can change it in Settings.",
			Kind = "Info",
			Duration = 6,
		})
	end
end

-- What the Auto check found (for Settings and tests): { Checked, Slow, AverageFrameTime }.
function GraphicsController.AutoCheck()
	return { Checked = checked, Slow = slow, AverageFrameTime = lastAverage }
end

function GraphicsController.Init() end

function GraphicsController.Start()
	CollectionService:GetInstanceAddedSignal("CYL_Particles"):Connect(applyParticles)
	local connection
	connection = RunService.Heartbeat:Connect(function(dt)
		if checked then
			connection:Disconnect()
			return
		end
		GraphicsController.SampleFrame(dt)
	end)
end

return GraphicsController
