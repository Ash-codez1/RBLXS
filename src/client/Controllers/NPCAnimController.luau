--[[
	NPCAnimController  (StarterPlayerScripts.Client.Controllers.NPCAnimController)
	Animates the people of Lifeville on this device only. NPCService (server)
	builds them and tags each rig CYL_NPCRig, but doesn't animate anyone.
	Animations a client starts on these rigs aren't sent to anyone else, so
	each device animates only the people its own camera is near:
	  • High graphics: everyone within Range studs plays an idle loop, plus
	    their dance, or a wave / point every 8–16 s (rig attribute
	    CYL_Gesture); walkers (CYL_Walker) play a walk cycle while moving.
	  • Low graphics: only the walkers' walk cycle, within LowRange studs;
	    everyone else stands still.
	  • Nobody animates while a menu covers the 3D world.
	People further away stop animating. Checked every Interval seconds.

	NPCAnimController.Step(dt)     one check (the loop calls it)
	NPCAnimController.Playing(rig) -> { [animationName]: true }
	NPCAnimController.Animating()  -> how many people are animating now
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local NPCs = require(ReplicatedStorage:WaitForChild("Shared").Data.NPCs)

local GraphicsController = require(script.Parent.GraphicsController)
local UIController = require(script.Parent.UIController)

local NPCAnimController = {}
NPCAnimController.Priority = 59
NPCAnimController.Range = 80 -- studs from the camera (High graphics)
NPCAnimController.LowRange = 50 -- walkers only (Low graphics)
NPCAnimController.Interval = 0.5
NPCAnimController.GestureGap = { 8, 16 } -- seconds between waves / points

local LOOPED = { Idle = true, Walk = true, Dance = true }

local rigs = {}
local rng = Random.new()

local function register(model: Instance)
	if not model:IsA("Model") or rigs[model] then
		return
	end
	rigs[model] = {
		Model = model,
		Gesture = model:GetAttribute("CYL_Gesture"),
		Walker = model:GetAttribute("CYL_Walker") == true,
		Tracks = {},
		Broken = {},
		Near = false,
		NextGesture = 0,
		LastPosition = nil,
	}
end

local function unregister(model: Instance)
	local rig = rigs[model]
	if not rig then
		return
	end
	rigs[model] = nil
	for _, track in pairs(rig.Tracks) do
		pcall(function()
			track:Stop(0)
			track:Destroy()
		end)
	end
end

local function load(rig, key: string)
	if rig.Broken[key] then
		return nil
	end
	if not rig.Animator then
		local humanoid = rig.Model:FindFirstChildOfClass("Humanoid")
		rig.Animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
		if not rig.Animator then
			return nil -- not arrived yet; try again next check
		end
	end
	local ok, track = pcall(function()
		local animation = Instance.new("Animation")
		animation.Name = key
		animation.AnimationId = NPCs.Animations[key]
		return rig.Animator:LoadAnimation(animation)
	end)
	if not ok or not track then
		rig.Broken[key] = true -- e.g. the animation can't load: they stand still
		return nil
	end
	track.Looped = LOOPED[key] == true
	rig.Tracks[key] = track
	return track
end

local function setPlaying(rig, key: string, want: boolean)
	local track = rig.Tracks[key]
	if want then
		track = track or load(rig, key)
		if track and not track.IsPlaying then
			track:Play(0.3)
		end
	elseif track and track.IsPlaying then
		track:Stop(0.3)
	end
end

local function gap(): number
	return rng:NextNumber(NPCAnimController.GestureGap[1], NPCAnimController.GestureGap[2])
end

function NPCAnimController.Step(dt: number?)
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else nil
	local visible = UIController.WorldVisible()
	local low = GraphicsController.IsLow()
	local range = if low then NPCAnimController.LowRange else NPCAnimController.Range
	local now = os.clock()
	for model, rig in pairs(rigs) do
		rig.Root = rig.Root or model:FindFirstChild("HumanoidRootPart")
		local root = rig.Root
		if not root or not model.Parent then
			continue
		end
		local position = root.Position
		local moving = false
		if rig.Walker then
			local last = rig.LastPosition
			if last and dt and dt > 0 then
				local dx, dz = position.X - last.X, position.Z - last.Z
				moving = math.sqrt(dx * dx + dz * dz) / dt > 0.5
			end
			rig.LastPosition = position
		end
		local near = visible and eye ~= nil and (position - eye).Magnitude <= range
		if near and not rig.Near then
			rig.NextGesture = now + gap() -- not the moment they come into view
		end
		rig.Near = near
		local full = near and not low
		setPlaying(rig, "Idle", full)
		setPlaying(rig, "Dance", full and rig.Gesture == "Dance")
		if rig.Walker then
			setPlaying(rig, "Walk", near and moving)
		end
		local gesture = rig.Gesture
		if gesture == "Wave" or gesture == "Point" then
			if not full then
				setPlaying(rig, gesture, false)
			elseif now >= rig.NextGesture then
				rig.NextGesture = now + gap()
				local track = rig.Tracks[gesture] or load(rig, gesture)
				if track then
					track:Play(0.2)
				end
			end
		end
	end
end

function NPCAnimController.Playing(model: Instance): { [string]: boolean }
	local out = {}
	local rig = rigs[model]
	for key, track in pairs(rig and rig.Tracks or {}) do
		if track.IsPlaying then
			out[key] = true
		end
	end
	return out
end

function NPCAnimController.Animating(): number
	local count = 0
	for model in pairs(rigs) do
		if next(NPCAnimController.Playing(model)) then
			count += 1
		end
	end
	return count
end

function NPCAnimController.Init() end

function NPCAnimController.Start()
	for _, model in ipairs(CollectionService:GetTagged("CYL_NPCRig")) do
		register(model)
	end
	CollectionService:GetInstanceAddedSignal("CYL_NPCRig"):Connect(register)
	CollectionService:GetInstanceRemovedSignal("CYL_NPCRig"):Connect(unregister)
	GraphicsController.Changed:Connect(function()
		NPCAnimController.Step(nil)
	end)
	local last = os.clock()
	while true do
		task.wait(NPCAnimController.Interval)
		local now = os.clock()
		NPCAnimController.Step(now - last)
		last = now
	end
end

return NPCAnimController
