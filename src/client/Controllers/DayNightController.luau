--[[
	DayNightController  (StarterPlayerScripts.Client.Controllers.DayNightController)
	Lifeville's day and night: the sky (Lighting.ClockTime) follows the shared
	server clock (World.ClockTimeAt), so every player sees the same time with
	no network traffic. A full day lasts World.DayLengthSeconds (12 min).
	At dusk street lamps glow and windows light up; at dawn they switch off.
	The switch is spread over a few frames (ChunkSize parts per frame), so
	dusk doesn't stall a phone for a frame.
	Low graphics (cheaper on phones):
	  • street lamps and ceiling lights (CYL_CeilingLight) glow without
	    casting light;
	  • windows are solid instead of see-through glass (lit ones too);
	  • the sky moves every LowInterval seconds instead of every second.
	DayNightController.Override(hour?) pins the time (Life Reveal showcase).
]]

local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local World = require(ReplicatedStorage:WaitForChild("Shared").Data.World)

local GraphicsController = require(script.Parent.GraphicsController)

local DayNightController = {}
DayNightController.Priority = 56
DayNightController.Interval = 1 -- seconds between sky updates
DayNightController.LowInterval = 10 -- on Low graphics
DayNightController.ChunkSize = 150 -- parts changed per frame at dusk and dawn

local WINDOW_NIGHT = Color3.fromRGB(255, 226, 150)

local override: number? = nil
local night: boolean? = nil
local applyToken = 0
local windowDay: { [BasePart]: { Color: Color3, Material: Enum.Material, Transparency: number } } = {}

function DayNightController.ClockTime(): number
	if override then
		return override
	end
	return World.ClockTimeAt(workspace:GetServerTimeNow())
end

function DayNightController.IsNight(): boolean
	return World.IsNight(DayNightController.ClockTime())
end

local function applyLamp(part: BasePart, on: boolean)
	part.Material = if on then Enum.Material.Neon else Enum.Material.SmoothPlastic
	local light = part:FindFirstChildOfClass("PointLight")
	if light then
		light.Enabled = on and not GraphicsController.IsLow()
	end
end

-- Lights inside buildings: on day and night (rooms need them), never on Low.
local function applyCeiling(part: BasePart)
	local light = part:FindFirstChildOfClass("PointLight")
	if light then
		light.Enabled = not GraphicsController.IsLow()
	end
end

local function applyWindow(part: BasePart, on: boolean)
	if not windowDay[part] then
		windowDay[part] = { Color = part.Color, Material = part.Material, Transparency = part.Transparency }
		part.Destroying:Connect(function()
			windowDay[part] = nil
		end)
	end
	local day = windowDay[part]
	if on then
		part.Color = WINDOW_NIGHT
		part.Material = Enum.Material.Neon
		part.Transparency = 0 -- solid: see-through parts cost more to draw
	elseif GraphicsController.IsLow() then
		part.Color = day.Color
		part.Material = Enum.Material.SmoothPlastic
		part.Transparency = 0
	else
		part.Color = day.Color
		part.Material = day.Material
		part.Transparency = day.Transparency
	end
end

--[[
	Gives every lamp, ceiling light and window its current look. The first
	ChunkSize parts change straight away, the rest one chunk per frame; a
	newer call (a quick switch back, or a graphics change) takes over.
]]
function DayNightController.ApplyAll()
	applyToken += 1
	local token = applyToken
	local on = night == true
	task.spawn(function()
		local count = 0
		local function step(): boolean
			count += 1
			if count % DayNightController.ChunkSize == 0 then
				task.wait()
				return token == applyToken
			end
			return true
		end
		for _, part in ipairs(CollectionService:GetTagged("CYL_Lamp")) do
			applyLamp(part, on)
			if not step() then
				return
			end
		end
		for _, part in ipairs(CollectionService:GetTagged("CYL_CeilingLight")) do
			applyCeiling(part)
			if not step() then
				return
			end
		end
		for _, part in ipairs(CollectionService:GetTagged("CYL_Window")) do
			applyWindow(part, on)
			if not step() then
				return
			end
		end
	end)
end

function DayNightController.Step()
	local clock = DayNightController.ClockTime()
	Lighting.ClockTime = clock
	local isNight = World.IsNight(clock)
	if isNight ~= night then
		night = isNight
		DayNightController.ApplyAll()
	end
end

-- Seconds until the next sky update.
function DayNightController.CurrentInterval(): number
	return if GraphicsController.IsLow() then DayNightController.LowInterval else DayNightController.Interval
end

-- Pins the sky to `hour` (nil returns to the shared clock).
function DayNightController.Override(hour: number?)
	override = hour
	DayNightController.Step()
end

function DayNightController.Init() end

function DayNightController.Start()
	CollectionService:GetInstanceAddedSignal("CYL_Lamp"):Connect(function(part)
		applyLamp(part, night == true)
	end)
	CollectionService:GetInstanceAddedSignal("CYL_CeilingLight"):Connect(applyCeiling)
	CollectionService:GetInstanceAddedSignal("CYL_Window"):Connect(function(part)
		applyWindow(part, night == true)
	end)
	GraphicsController.Changed:Connect(DayNightController.ApplyAll)
	DayNightController.Step()
	while true do
		task.wait(DayNightController.CurrentInterval())
		DayNightController.Step()
	end
end

return DayNightController
