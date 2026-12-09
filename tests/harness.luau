--[[
	Test harness for running the game's real ModuleScripts outside Roblox, using Lune
	(https://lune-org.github.io). It builds a fake instance tree that mirrors
	default.project.json and fakes just enough of the Roblox API
	(game:GetService, Instance.new, Players, DataStoreService, Color3, Enum...).

	Not shipped to Roblox: Rojo only syncs src/.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local Harness = {}
Harness.eventErrors = {}
local Math3D = require("./math3d")
Harness.Math3D = Math3D

local ROOT = "src"

-- ===== Minimal signal for fake Roblox events =====
local function fakeEvent()
	local handlers = {}
	local event = {}
	function event:Connect(fn)
		table.insert(handlers, fn)
		return { Disconnect = function()
			local i = table.find(handlers, fn)
			if i then
				table.remove(handlers, i)
			end
		end }
	end
	-- How many handlers are connected (for leak checks).
	function event:_handlerCount(): number
		return #handlers
	end
	function event:Fire(...)
		for _, fn in ipairs(table.clone(handlers)) do
			task.spawn(function(...)
				local ok, err = xpcall(fn, debug.traceback, ...)
				if not ok then
					table.insert(Harness.eventErrors, tostring(err))
					print("[event handler error] " .. tostring(err))
				end
			end, ...)
		end
	end
	return event
end
Harness.fakeEvent = fakeEvent

-- ===== Deterministic Random (same API shape as Roblox's Random) =====
local FakeRandom = {}
FakeRandom.__index = FakeRandom
function FakeRandom.new(seed: number?)
	-- Scramble the seed so small/consecutive seeds don't start with tiny values
	-- (a weakness of plain Park-Miller), then warm up a few steps.
	local raw = math.floor(seed or (os.clock() * 1e6))
	local state = (raw * 2654435761 + 12345) % 2147483647
	if state <= 0 then
		state += 2147483646
	end
	local rng = setmetatable({ _s = state }, FakeRandom)
	for _ = 1, 4 do
		rng:_next()
	end
	return rng
end
function FakeRandom:_next()
	self._s = (self._s * 48271) % 2147483647 -- Park-Miller
	return self._s / 2147483647
end
function FakeRandom:NextNumber(min: number?, max: number?)
	local x = self:_next()
	if min then
		return min + (max - min) * x
	end
	return x
end
function FakeRandom:NextInteger(min: number, max: number)
	if max < min then
		error("invalid argument #2 to 'NextInteger' (interval is empty)", 2) -- as on Roblox
	end
	return min + math.floor(self:_next() * (max - min + 1))
end
Harness.Random = FakeRandom

-- ===== Fake Roblox datatypes (just enough for UI code) =====
local function vec2(x, y)
	return setmetatable({ X = x or 0, Y = y or 0, _type = "Vector2" }, {
		__add = function(a, b)
			return vec2(a.X + b.X, a.Y + b.Y)
		end,
	})
end
local udim2mt
local function udim2(xs, xo, ys, yo)
	return setmetatable({ X = { Scale = xs or 0, Offset = xo or 0 }, Y = { Scale = ys or 0, Offset = yo or 0 }, _type = "UDim2" }, udim2mt)
end
udim2mt = {
	__add = function(a, b)
		return udim2(a.X.Scale + b.X.Scale, a.X.Offset + b.X.Offset, a.Y.Scale + b.Y.Scale, a.Y.Offset + b.Y.Offset)
	end,
}
local Datatypes = {
	Vector2 = { new = vec2, zero = vec2(0, 0), one = vec2(1, 1) },
	Vector3 = Math3D.Vector3,
	CFrame = Math3D.CFrame,
	NumberRange = { new = function(min, max)
		return { Min = min, Max = max or min }
	end },
	PhysicalProperties = { new = function(...)
		return { ... }
	end },
	UDim2 = {
		new = udim2,
		fromScale = function(x, y)
			return udim2(x, 0, y, 0)
		end,
		fromOffset = function(x, y)
			return udim2(0, x, 0, y)
		end,
	},
	UDim = { new = function(s, o)
		return { Scale = s, Offset = o }
	end },
	Color3 = {
		fromRGB = function(r, g, b)
			return { R = r / 255, G = g / 255, B = b / 255 }
		end,
		new = function(r, g, b)
			return { R = r, G = g, B = b }
		end,
		fromHex = function(hex)
			local r, g, b = tostring(hex):match("^#?(%x%x)(%x%x)(%x%x)$")
			assert(r, "bad hex colour " .. tostring(hex))
			return { R = tonumber(r, 16) / 255, G = tonumber(g, 16) / 255, B = tonumber(b, 16) / 255 }
		end,
	},
	ColorSequence = { new = function(...)
		return { _type = "ColorSequence", ... }
	end },
	ColorSequenceKeypoint = { new = function(t, c)
		return { Time = t, Value = c }
	end },
	NumberSequence = { new = function(...)
		return { _type = "NumberSequence", ... }
	end },
	NumberSequenceKeypoint = { new = function(t, v)
		return { Time = t, Value = v }
	end },
	Font = { new = function(family, weight)
		return { Family = family, Weight = weight }
	end },
	TweenInfo = { new = function(...)
		return { ... }
	end },
}
Harness.Datatypes = Datatypes

-- Enum items are unique tables so equality works: Enum.KeyCode.One == Enum.KeyCode.One
local enumCache = {}
local FakeEnum = setmetatable({}, {
	__index = function(_, enumName)
		enumCache[enumName] = enumCache[enumName] or setmetatable({}, {
			__index = function(items, itemName)
				local item = { Name = itemName, EnumType = enumName, Value = 1000 }
				rawset(items, itemName, item)
				return item
			end,
		})
		return enumCache[enumName]
	end,
})
Harness.Enum = FakeEnum

-- ===== Fake instances =====
local CLASS_PARENTS = {
	Frame = "GuiObject", TextLabel = "GuiObject", ImageLabel = "GuiObject", ScrollingFrame = "GuiObject",
	CanvasGroup = "GuiObject", TextBox = "GuiObject", TextButton = "GuiButton", ImageButton = "GuiButton",
	GuiButton = "GuiObject", GuiObject = "GuiBase2d", ScreenGui = "LayerCollector", LayerCollector = "GuiBase2d",
	BloomEffect = "PostEffect", SunRaysEffect = "PostEffect", BlurEffect = "PostEffect",
	DepthOfFieldEffect = "PostEffect", ColorCorrectionEffect = "PostEffect",
	Part = "FormFactorPart", FormFactorPart = "BasePart", WedgePart = "FormFactorPart", CornerWedgePart = "BasePart",
	TrussPart = "BasePart", MeshPart = "BasePart", UnionOperation = "BasePart", SpawnLocation = "Part", Seat = "Part",
	BasePart = "PVInstance", Model = "PVInstance", Workspace = "Model",
	SurfaceGui = "LayerCollector", BillboardGui = "LayerCollector",
	PointLight = "Light", SpotLight = "Light", SurfaceLight = "Light",
}
local BASE_PART = { Part = true, WedgePart = true, CornerWedgePart = true, TrussPart = true, MeshPart = true, UnionOperation = true, SpawnLocation = true, Seat = true }
Harness.isBasePart = function(className)
	return BASE_PART[className] == true
end
local function isA(className, target)
	local c = className
	while c do
		if c == target or target == "Instance" then
			return true
		end
		c = CLASS_PARENTS[c]
	end
	return false
end

local EVENT_NAMES = {
	Activated = true, MouseEnter = true, MouseLeave = true, InputBegan = true, InputEnded = true,
	InputChanged = true, SelectionGained = true, SelectionLost = true, FocusLost = true, Focused = true,
	Changed = true, MouseButton1Click = true, AncestryChanged = true, ChildAdded = true, Destroying = true,
	CharacterAdded = true, CharacterRemoving = true,
	Triggered = true, TriggerEnded = true, PromptShown = true, PromptHidden = true, MoveToFinished = true,
	Touched = true, TouchEnded = true, Running = true, Died = true, Seated = true, Ended = true, Stopped = true,
}

local Instance = {}
local function newInstance(className: string, name: string?)
	-- Common Roblox property defaults so reads of untouched properties behave.
	local props = {
		ClassName = className,
		Name = name or className,
		Rotation = 0,
		Visible = true,
		-- As in Roblox: buttons, text boxes and scrolling frames take taps;
		-- frames, labels and images let them through unless a script sets it.
		Active = className == "TextButton" or className == "ImageButton" or className == "TextBox" or className == "ScrollingFrame",
		Enabled = true,
		BackgroundTransparency = 0,
		GroupTransparency = 0,
		TextTransparency = 0,
		Text = if className == "TextLabel" or className == "TextButton" or className == "TextBox" then "Label" else nil,
	}
	if BASE_PART[className] then
		props.CFrame = Math3D.CFrame.new()
		props.Size = Math3D.Vector3.new(4, 1, 2)
		props.Anchored = false
		props.CanCollide = true
		props.CanTouch = true
		props.CanQuery = true
		props.Transparency = 0
		props.CastShadow = true
	elseif className == "Model" then
		props.WorldPivot = nil
	elseif className == "Sound" then
		-- Sounds "load" at once here, like a sound that is already cached.
		props.Volume = 0.5
		props.TimePosition = 0
		props.Looped = false
		props.Playing = false
		props.IsLoaded = true
		props.PlaybackRegionsEnabled = false
	end
	local inst = { _children = {}, _props = props, _events = {}, _signals = {}, _attrs = {}, _tags = {} }
	local parent = nil
	local mt = {}
	mt.__index = function(self, key)
		if key == "Parent" then
			return parent
		end
		local props = rawget(self, "_props")
		if key == "Position" and props.CFrame and BASE_PART[props.ClassName] then
			return props.CFrame.Position
		end
		local value = props[key]
		if value ~= nil then
			return value
		end
		local method = Instance[key]
		if method then
			return method
		end
		for _, child in ipairs(rawget(self, "_children")) do
			if child.Name == key then
				return child
			end
		end
		if EVENT_NAMES[key] then
			local events = rawget(self, "_events")
			events[key] = events[key] or fakeEvent()
			return events[key]
		end
		return nil
	end
	mt.__newindex = function(self, key, value)
		if key == "Parent" then
			if value ~= nil and rawget(self, "_destroyed") then
				-- Roblox locks a destroyed instance's Parent.
				error(("The Parent property of %s is locked, current parent: NULL, new parent %s"):format(tostring(rawget(self, "_props").Name), tostring(value.Name)), 2)
			end
			if parent then
				local siblings = rawget(parent, "_children")
				local i = table.find(siblings, self)
				if i then
					table.remove(siblings, i)
				end
			end
			parent = value
			if value then
				table.insert(rawget(value, "_children"), self)
			end
		else
			local props = rawget(self, "_props")
			if key == "Position" and BASE_PART[props.ClassName] then
				key = "CFrame"
				value = props.CFrame.Rotation + value
			end
			props[key] = value
			local signal = rawget(self, "_signals")[key]
			if signal then
				signal:Fire()
			end
			local hook = rawget(self, "_onSet")
			if hook then
				hook(self, key)
			end
		end
	end
	setmetatable(inst, mt)
	if className == "RemoteEvent" then
		inst.OnServerEvent = fakeEvent()
		inst.OnClientEvent = fakeEvent()
		inst.Fired = {}
		inst.FireClient = function(self, player, ...)
			table.insert(self.Fired, { Player = player, Args = table.pack(...) })
			if self.Bridge then
				self.Bridge(player, ...)
			end
		end
		inst.FireAllClients = function(self, ...)
			table.insert(self.Fired, { Player = "ALL", Args = table.pack(...) })
			if self.Bridges then
				for target in pairs(self.Bridges) do
					self.Bridge(target, ...)
				end
			end
		end
	end
	return inst
end
Harness.newInstance = newInstance

function Instance:FindFirstChild(name, recursive)
	for _, child in ipairs(rawget(self, "_children")) do
		if child.Name == name then
			return child
		end
	end
	if recursive then
		for _, child in ipairs(rawget(self, "_children")) do
			local found = child:FindFirstChild(name, true)
			if found then
				return found
			end
		end
	end
	return nil
end
function Instance:WaitForChild(name)
	local child = self:FindFirstChild(name)
	assert(child, "WaitForChild: " .. tostring(name) .. " not found under " .. self.Name)
	return child
end
function Instance:GetChildren()
	return table.clone(rawget(self, "_children"))
end
function Instance:GetDescendants()
	local out = {}
	for _, child in ipairs(rawget(self, "_children")) do
		table.insert(out, child)
		for _, d in ipairs(child:GetDescendants()) do
			table.insert(out, d)
		end
	end
	return out
end
function Instance:IsA(className)
	return isA(self.ClassName, className)
end
function Instance:FindFirstChildOfClass(className)
	for _, child in ipairs(rawget(self, "_children")) do
		if child.ClassName == className then
			return child
		end
	end
	return nil
end
function Instance:FindFirstChildWhichIsA(className)
	for _, child in ipairs(rawget(self, "_children")) do
		if child:IsA(className) then
			return child
		end
	end
	return nil
end
function Instance:GetPropertyChangedSignal(prop)
	local signals = rawget(self, "_signals")
	signals[prop] = signals[prop] or fakeEvent()
	return signals[prop]
end
function Instance:SetAttribute(key, value)
	rawget(self, "_attrs")[key] = value
end
function Instance:GetAttribute(key)
	return rawget(self, "_attrs")[key]
end
function Instance:GetAttributes()
	return table.clone(rawget(self, "_attrs"))
end
-- Like Roblox: Destroying fires first (still in place), then the instance
-- leaves its parent and every descendant is destroyed too.
function Instance:Destroy()
	if rawget(self, "_destroyed") then
		return
	end
	rawset(self, "_destroyed", true)
	local destroying = rawget(self, "_events").Destroying
	if destroying then
		destroying:Fire()
	end
	self.Parent = nil
	for _, child in ipairs(self:GetChildren()) do
		child:Destroy()
	end
end
function Instance:ClearAllChildren()
	for _, child in ipairs(self:GetChildren()) do
		child:Destroy()
	end
end
function Instance:IsDescendantOf(ancestor)
	local node = self.Parent
	while node do
		if node == ancestor then
			return true
		end
		node = node.Parent
	end
	return false
end
function Instance:FindFirstAncestorOfClass(className)
	local node = self.Parent
	while node do
		if node.ClassName == className then
			return node
		end
		node = node.Parent
	end
	return nil
end
function Instance:FindFirstAncestorWhichIsA(className)
	local node = self.Parent
	while node do
		if node:IsA(className) then
			return node
		end
		node = node.Parent
	end
	return nil
end
function Instance:FindFirstAncestor(name)
	local node = self.Parent
	while node do
		if node.Name == name then
			return node
		end
		node = node.Parent
	end
	return nil
end
function Instance:GetFullName()
	local parts = { self.Name }
	local node = self.Parent
	while node and node.ClassName ~= "DataModel" do
		table.insert(parts, 1, node.Name)
		node = node.Parent
	end
	return table.concat(parts, ".")
end
function Instance:Clone()
	local copy = Harness.newInstance(self.ClassName, self.Name)
	for key, value in pairs(rawget(self, "_props")) do
		rawget(copy, "_props")[key] = value
	end
	for key, value in pairs(rawget(self, "_attrs")) do
		rawget(copy, "_attrs")[key] = value
	end
	for tag in pairs(rawget(self, "_tags")) do
		rawget(copy, "_tags")[tag] = true
	end
	for _, child in ipairs(rawget(self, "_children")) do
		child:Clone().Parent = copy
	end
	return copy
end
function Instance:AddTag(tag)
	rawget(self, "_tags")[tag] = true
	if Harness.onTagAdded then
		Harness.onTagAdded(self, tag)
	end
end
function Instance:RemoveTag(tag)
	rawget(self, "_tags")[tag] = nil
end
function Instance:HasTag(tag)
	return rawget(self, "_tags")[tag] == true
end
function Instance:GetTags()
	local out = {}
	for tag in pairs(rawget(self, "_tags")) do
		table.insert(out, tag)
	end
	return out
end
-- PVInstance pivots (BaseParts and Models).
local function partsOf(inst)
	local out = {}
	if BASE_PART[inst.ClassName] then
		table.insert(out, inst)
	end
	for _, d in ipairs(inst:GetDescendants()) do
		if BASE_PART[d.ClassName] then
			table.insert(out, d)
		end
	end
	return out
end
Harness.partsOf = partsOf
function Instance:GetPivot()
	if BASE_PART[self.ClassName] then
		return self.CFrame
	end
	local primary = rawget(self, "_props").PrimaryPart
	if primary then
		return primary.CFrame
	end
	local pivot = rawget(self, "_props").WorldPivot
	if pivot then
		return pivot
	end
	local cf, size = self:GetBoundingBox()
	return cf
end
function Instance:PivotTo(target)
	local delta = target * self:GetPivot():Inverse()
	for _, part in ipairs(partsOf(self)) do
		part.CFrame = delta * part.CFrame
	end
	local props = rawget(self, "_props")
	if props.WorldPivot and not props.PrimaryPart then
		props.WorldPivot = delta * props.WorldPivot
	end
end
function Instance:GetBoundingBox()
	local V3 = Math3D.Vector3
	local minV, maxV
	for _, part in ipairs(partsOf(self)) do
		local half = part.Size / 2
		for _, sx in ipairs({ -1, 1 }) do
			for _, sy in ipairs({ -1, 1 }) do
				for _, sz in ipairs({ -1, 1 }) do
					local corner = part.CFrame * V3.new(half.X * sx, half.Y * sy, half.Z * sz)
					minV = if minV then minV:Min(corner) else corner
					maxV = if maxV then maxV:Max(corner) else corner
				end
			end
		end
	end
	if not minV then
		return Math3D.CFrame.new(), V3.zero
	end
	return Math3D.CFrame.new((minV + maxV) / 2), maxV - minV
end
function Instance:GetExtentsSize()
	local _, size = self:GetBoundingBox()
	return size
end
--[[
	Humanoid:MoveTo like Roblox: the humanoid walks at WalkSpeed; MoveToFinished
	fires true when it gets there, or false if it hasn't after
	Harness.MoveToTimeout (Roblox: 8 s), stopping where it had got to. A new
	MoveTo replaces the old one from wherever the walker is by then.
]]
Harness.MoveToTimeout = 8
function Instance:MoveTo(target)
	if self.ClassName == "Humanoid" then
		rawset(self, "_moveTarget", target)
		local model = self.Parent
		local root = model and model:FindFirstChild("HumanoidRootPart")
		local finished = self.MoveToFinished
		if not root then
			task.defer(function()
				finished:Fire(true)
			end)
			return
		end
		local function place(point)
			model:PivotTo(root.CFrame.Rotation + point + Math3D.Vector3.new(0, root.CFrame.Y - point.Y, 0))
		end
		local start = Math3D.Vector3.new(root.CFrame.X, target.Y, root.CFrame.Z)
		local distance = (target - start).Magnitude
		local speed = tonumber(self.WalkSpeed) or 16
		local move = {}
		rawset(self, "_move", move) -- a newer MoveTo replaces this walk where it has got to
		local limit = Harness.MoveToTimeout
		task.spawn(function()
			local began = os.clock()
			while rawget(self, "_move") == move do
				task.wait(0.1)
				if rawget(self, "_move") ~= move then
					return
				end
				local elapsed = os.clock() - began
				local arrived = elapsed * speed >= distance
				place(if arrived then target else start:Lerp(target, math.min(1, elapsed * speed / math.max(distance, 1e-6))))
				if arrived or elapsed >= limit then
					rawset(self, "_move", nil)
					finished:Fire(arrived)
					return
				end
			end
		end)
	else
		self:PivotTo(Math3D.CFrame.new(target))
	end
end
function Instance:LoadAnimation(animation)
	local track = { Animation = animation, IsPlaying = false, Looped = false, Speed = 1, Length = 1, Stopped = Harness.fakeEvent(), Ended = Harness.fakeEvent() }
	function track:Play()
		self.IsPlaying = true
	end
	function track:Stop()
		self.IsPlaying = false
		self.Stopped:Fire()
	end
	function track:AdjustSpeed(speed)
		self.Speed = speed
	end
	function track:Destroy() end
	local loaded = rawget(self, "_tracks") or {}
	rawset(self, "_tracks", loaded)
	table.insert(loaded, track)
	return track
end
function Instance:GetPlayingAnimationTracks()
	local out = {}
	for _, track in ipairs(rawget(self, "_tracks") or {}) do
		if track.IsPlaying then
			table.insert(out, track)
		end
	end
	return out
end
function Instance:Play()
	rawset(self, "IsPlaying", true)
	if rawget(self, "_props").ClassName == "Sound" then
		self.Playing = true
		rawset(self, "Plays", (rawget(self, "Plays") or 0) + 1)
		rawset(self, "PlayedFrom", self.TimePosition)
	end
end
function Instance:Stop()
	rawset(self, "IsPlaying", false)
	if rawget(self, "_props").ClassName == "Sound" then
		self.Playing = false
	end
end
function Instance:Emit(count)
	rawset(self, "Emitted", (rawget(self, "Emitted") or 0) + (count or 1))
end
function Instance:ChangeState(state)
	rawset(self, "_state", state)
end
function Instance:GetState()
	return rawget(self, "_state") or Harness.Enum.HumanoidStateType.Running
end
function Instance:SetStateEnabled() end
function Instance:Kick(message)
	rawset(self, "KickedWith", message)
	self.Parent = nil
end

-- Builds instances from a directory using Rojo's file conventions.
local function buildTree(path: string, name: string, parent)
	local isDir = fs.isDir(path)
	local node
	if isDir and fs.isFile(path .. "/init.luau") then
		node = newInstance("ModuleScript", name)
		rawset(node, "_source", path .. "/init.luau")
	elseif isDir then
		node = newInstance("Folder", name)
	else
		local base, kind = name:match("^(.-)%.(%a+)$")
		if kind == "server" then
			node = newInstance("Script", base)
		elseif kind == "client" then
			node = newInstance("LocalScript", base)
		else
			node = newInstance("ModuleScript", name)
		end
		rawset(node, "_source", path)
	end
	if isDir then
		for _, entry in ipairs(fs.readDir(path)) do
			if entry ~= "init.luau" then
				local childName = entry:gsub("%.luau$", "")
				buildTree(path .. "/" .. entry, childName, node)
			end
		end
	end
	node.Parent = parent
	return node
end

-- ===== Environment =====
function Harness.new(options)
	options = options or {}
	local self = {}
	local moduleCache = {}

	local DataModel = newInstance("DataModel", "Game")
	local ReplicatedStorage = newInstance("ReplicatedStorage", "ReplicatedStorage")
	ReplicatedStorage.Parent = DataModel
	local ServerScriptService = newInstance("ServerScriptService", "ServerScriptService")
	ServerScriptService.Parent = DataModel
	local PlayersService = newInstance("Players", "Players")
	PlayersService.Parent = DataModel

	buildTree(ROOT .. "/shared", "Shared", ReplicatedStorage)
	buildTree(ROOT .. "/server", "Server", ServerScriptService)
	local StarterPlayerScripts = newInstance("StarterPlayerScripts", "StarterPlayerScripts")
	StarterPlayerScripts.Parent = DataModel
	buildTree(ROOT .. "/client", "Client", StarterPlayerScripts)
	local Lighting = newInstance("Lighting", "Lighting")
	Lighting.GlobalShadows = true
	Lighting.Parent = DataModel
	newInstance("BloomEffect").Parent = Lighting
	local SoundService = newInstance("SoundService", "SoundService")
	SoundService.Parent = DataModel
	local Workspace = newInstance("Workspace", "Workspace")
	Workspace.Parent = DataModel
	Workspace.Gravity = 196.2
	local camera = newInstance("Camera", "Camera")
	camera.CFrame = Math3D.CFrame.new(0, 20, 30)
	camera.FieldOfView = 70
	camera.CameraType = FakeEnum.CameraType.Custom
	camera.Parent = Workspace
	Workspace.CurrentCamera = camera
	local terrain = newInstance("Terrain", "Terrain")
	terrain.Parent = Workspace
	Workspace.Terrain = terrain
	-- Terrain isn't modelled; FillBlock calls are recorded for tests.
	self.terrainFills = {}
	rawset(terrain, "FillBlock", function(_, cframe, size, material)
		table.insert(self.terrainFills, { CFrame = cframe, Size = size, Material = material })
	end)
	local serverTimeOffset = 0
	local clockBase = os.time() - os.clock() -- real Unix time, like Roblox's server clock
	rawset(Workspace, "GetServerTimeNow", function()
		return clockBase + os.clock() + serverTimeOffset
	end)
	function self.setServerTimeOffset(seconds: number)
		serverTimeOffset = seconds
	end
	self.workspace = Workspace

	-- Errors thrown inside spawned threads are recorded so tests can fail on them.
	self.errors = {}
	self.warnings = {}
	local function guard(fn)
		if type(fn) ~= "function" then
			return fn
		end
		return function(...)
			local ok, err = xpcall(fn, debug.traceback, ...)
			if not ok then
				table.insert(self.errors, tostring(err))
				if not options.QuietErrors then
					print("[thread error] " .. tostring(err))
				end
			end
		end
	end
	-- Threads the game started that haven't finished yet (for leak checks):
	-- thread -> the function it runs.
	local liveThreads = {}
	local function tracked(fn)
		if type(fn) ~= "function" then
			return fn -- task.spawn(thread, ...) resumes a waiting thread
		end
		local guarded = guard(fn)
		return function(...)
			local thread = coroutine.running()
			liveThreads[thread] = fn
			guarded(...)
			liveThreads[thread] = nil
		end
	end
	local guardedTask = {
		wait = task.wait,
		cancel = function(thread)
			liveThreads[thread] = nil
			return task.cancel(thread)
		end,
		spawn = function(fn, ...)
			return task.spawn(tracked(fn), ...)
		end,
		defer = function(fn, ...)
			return task.defer(tracked(fn), ...)
		end,
		delay = function(t, fn, ...)
			return task.delay(t, tracked(fn), ...)
		end,
	}
	self.guard = guard

	-- Where a function was written, e.g. "UIController.luau:120".
	local function whereDefined(fn): string
		local source, line = debug.info(fn, "sl")
		local file = tostring(source):gsub('"%]$', ""):match("([^/\\]+)$") or "?"
		return file .. ":" .. tostring(line)
	end
	-- The game's threads that are still running (a loop, or waiting on
	-- something): { [where the function was written] = count }, total.
	function self.threads()
		local report, total = {}, 0
		for thread, fn in pairs(liveThreads) do
			if coroutine.status(thread) == "dead" then
				liveThreads[thread] = nil
			else
				local label = whereDefined(fn)
				report[label] = (report[label] or 0) + 1
				total += 1
			end
		end
		return report, total
	end

	PlayersService.PlayerAdded = fakeEvent()
	PlayersService.PlayerRemoving = fakeEvent()
	PlayersService.CharacterAutoLoads = true
	-- Friends lists for leaderboards: options.Friends[userId] = { { Id, Username, DisplayName }, ... }
	PlayersService.GetFriendsAsync = function(_, userId)
		local list = (options.Friends or {})[userId]
		if list == nil then
			error("Friends unavailable for " .. tostring(userId))
		end
		local pages = { IsFinished = true }
		function pages:GetCurrentPage()
			return list
		end
		function pages:AdvanceToNextPageAsync() end
		return pages
	end
	-- Builds a simple R15-shaped rig (enough parts for the world code).
	local function makeRig(name)
		local model = newInstance("Model", name or "Rig")
		local V3, CF = Math3D.Vector3, Math3D.CFrame
		local function part(partName, size, y)
			local p = newInstance("Part", partName)
			p.Size = size
			p.CFrame = CF.new(0, y, 0)
			p.Parent = model
			return p
		end
		local root = part("HumanoidRootPart", V3.new(2, 2, 1), 3)
		root.Transparency = 1
		part("LowerTorso", V3.new(2, 0.4, 1), 2.6)
		part("UpperTorso", V3.new(2, 1.6, 1), 3.6)
		part("Head", V3.new(1.2, 1.2, 1.2), 5)
		for _, limb in ipairs({ "LeftUpperArm", "RightUpperArm", "LeftUpperLeg", "RightUpperLeg" }) do
			part(limb, V3.new(1, 1.4, 1), 2)
		end
		local humanoid = newInstance("Humanoid", "Humanoid")
		humanoid.WalkSpeed = 16
		humanoid.HipHeight = 2
		humanoid.Parent = model
		newInstance("Animator", "Animator").Parent = humanoid
		model.PrimaryPart = root
		return model
	end
	self.makeRig = makeRig
	PlayersService.CreateHumanoidModelFromDescription = function(_, description, rigType)
		assert(description and description.ClassName == "HumanoidDescription", "CreateHumanoidModelFromDescription needs a HumanoidDescription")
		local rig = makeRig("NPC")
		rawset(rig, "_description", description)
		rawset(rig, "_rigType", rigType)
		return rig
	end
	PlayersService.GetPlayers = function()
		local list = {}
		for _, child in ipairs(PlayersService:GetChildren()) do
			if child.ClassName == "Player" then
				table.insert(list, child)
			end
		end
		return list
	end

	local tagSignals = {}
	local function tagSignal(tag)
		tagSignals[tag] = tagSignals[tag] or fakeEvent()
		return tagSignals[tag]
	end
	local CollectionService = {
		AddTag = function(_, inst, tag)
			rawget(inst, "_tags")[tag] = true
			tagSignal(tag):Fire(inst)
		end,
		RemoveTag = function(_, inst, tag)
			rawget(inst, "_tags")[tag] = nil
		end,
		HasTag = function(_, inst, tag)
			return rawget(inst, "_tags")[tag] == true
		end,
		GetTags = function(_, inst)
			return inst:GetTags()
		end,
		GetTagged = function(_, tag)
			local out = {}
			for _, d in ipairs(DataModel:GetDescendants()) do
				if rawget(d, "_tags")[tag] then
					table.insert(out, d)
				end
			end
			return out
		end,
		GetInstanceAddedSignal = function(_, tag)
			return tagSignal(tag)
		end,
		GetInstanceRemovedSignal = function(_, tag)
			return tagSignal("__removed__" .. tag)
		end,
	}
	self.CollectionService = CollectionService
	-- Tagged instances that arrive later (e.g. replicated from the server) announce themselves.
	function self.announceTags(root)
		for _, d in ipairs(root:GetDescendants()) do
			for tag in pairs(rawget(d, "_tags")) do
				tagSignal(tag):Fire(d)
			end
		end
	end

	local closeHandlers = {}
	local services = {
		Workspace = Workspace,
		CollectionService = CollectionService,
		ProximityPromptService = { Enabled = true, PromptTriggered = fakeEvent(), PromptShown = fakeEvent(), PromptHidden = fakeEvent() },
		Debris = { AddItem = function(_, inst, lifetime)
			task.delay(lifetime or 10, function()
				inst:Destroy()
			end)
		end },
		StarterGui = { SetCoreGuiEnabled = function() end, SetCore = function() end, GetCoreGuiEnabled = function()
			return true
		end },
		ReplicatedStorage = ReplicatedStorage,
		ServerScriptService = ServerScriptService,
		Players = PlayersService,
		RunService = {
			IsServer = function()
				return options.IsServer ~= false
			end,
			IsClient = function()
				return options.IsServer == false
			end,
			IsStudio = function()
				return options.IsStudio == true
			end,
			Heartbeat = fakeEvent(),
			RenderStepped = fakeEvent(),
			Stepped = fakeEvent(),
			BindToRenderStep = function() end,
			UnbindFromRenderStep = function() end,
		},
		TextService = {
			FilterStringAsync = function(_, text)
				if options.FilterFails then
					error("filter offline")
				end
				return {
					GetNonChatStringForBroadcastAsync = function()
						return (text:gsub("[Bb]adword", "#######"))
					end,
				}
			end,
		},
		Lighting = Lighting,
		SoundService = SoundService,
		ContentProvider = {
			Preloaded = {}, -- every content id asked for, in order
			PreloadAsync = function(cp, list, callback)
				for _, item in ipairs(list) do
					local id = if type(item) == "string" then item else item.SoundId
					table.insert(cp.Preloaded, id)
					if callback then
						callback(id, FakeEnum.AssetFetchStatus.Success)
					end
				end
			end,
		},
		TweenService = {
			Create = function(_, inst, _info, props)
				local tween = { PlaybackState = FakeEnum.PlaybackState.Begin, Completed = fakeEvent() }
				function tween:Play()
					for key, value in pairs(props) do
						inst[key] = value
					end
					self.PlaybackState = FakeEnum.PlaybackState.Completed
					local completed = self.Completed
					task.defer(function()
						completed:Fire(FakeEnum.PlaybackState.Completed)
					end)
				end
				function tween:Cancel() end
				return tween
			end,
		},
		ContextActionService = {
			Bound = {},
			BindAction = function(cas, name, fn)
				cas.Bound[name] = fn
			end,
			BindActionAtPriority = function(cas, name, fn)
				cas.Bound[name] = fn
			end,
			UnbindAction = function(cas, name)
				cas.Bound[name] = nil
			end,
		},
		GuiService = { SelectedObject = nil },
		UserInputService = {
			GamepadEnabled = options.Gamepad == true,
			TouchEnabled = options.Touch == true,
			KeyboardEnabled = options.Touch ~= true,
			MouseEnabled = options.Touch ~= true,
			MouseDeltaSensitivity = 1,
			GetLastInputType = function()
				return if options.Gamepad then FakeEnum.UserInputType.Gamepad1 else FakeEnum.UserInputType.Keyboard
			end,
			InputBegan = fakeEvent(),
			InputChanged = fakeEvent(),
			InputEnded = fakeEvent(),
		},
		MarketplaceService = {
			ProcessReceipt = nil,
			Prompts = {},
			OwnedPasses = options.OwnedPasses or {}, -- [userId .. ":" .. passId] = true
			PromptGamePassPurchaseFinished = fakeEvent(),
			UserOwnsGamePassAsync = function(service, userId, passId)
				if service.Unavailable then
					error("Marketplace unavailable")
				end
				return service.OwnedPasses[userId .. ":" .. passId] == true
			end,
			GetProductInfo = function(_, id)
				return { Name = "Item " .. tostring(id), PriceInRobux = 49 + id % 50 }
			end,
			PromptProductPurchase = function(service, player, id)
				table.insert(service.Prompts, { Kind = "Product", Player = player, Id = id })
			end,
			PromptGamePassPurchase = function(service, player, id)
				table.insert(service.Prompts, { Kind = "Pass", Player = player, Id = id })
			end,
		},
		BadgeService = {
			Awarded = {},
			Fails = false,
			AwardBadge = function(service, userId, badgeId)
				if service.Fails then
					error("Badge service unavailable")
				end
				table.insert(service.Awarded, { UserId = userId, BadgeId = badgeId })
				return true
			end,
			UserHasBadgeAsync = function(service, userId, badgeId)
				for _, a in ipairs(service.Awarded) do
					if a.UserId == userId and a.BadgeId == badgeId then
						return true
					end
				end
				return false
			end,
		},
		UserService = {
			GetUserInfosByUserIdsAsync = function(_, ids)
				local out = {}
				for _, id in ipairs(ids) do
					table.insert(out, { Id = id, Username = "user" .. id, DisplayName = "User " .. id })
				end
				return out
			end,
		},
		SocialService = {
			Prompts = 0,
			CanSendGameInviteAsync = function()
				return true
			end,
			PromptGameInvite = function(service)
				service.Prompts += 1
			end,
		},
		TeleportService = {
			Teleports = {},
			TeleportToPlaceInstance = function(service, placeId, jobId, player)
				if options.TeleportFails ~= false then
					error("Teleport isn't available in tests")
				end
				table.insert(service.Teleports, { PlaceId = placeId, JobId = jobId, Player = player })
			end,
		},
		HttpService = {
			-- Same shape as Roblox's: 36 hex characters and dashes, in braces unless false is passed.
			GenerateGUID = function(_, wrap)
				local guid = ("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"):gsub("[xy]", function(c)
					return ("%X"):format(if c == "x" then math.random(0, 15) else math.random(8, 11))
				end)
				return if wrap == false then guid else "{" .. guid .. "}"
			end,
			JSONEncode = function(_, value)
				return serde.encode("json", value)
			end,
			JSONDecode = function(_, text)
				return serde.decode("json", text)
			end,
		},
		DataStoreService = options.DataStoreService or {
			GetDataStore = function()
				error("StudioAccessToApisNotAllowed")
			end,
			GetRequestBudgetForRequestType = function()
				return 100
			end,
		},
	}

	local game = DataModel
	rawset(game, "JobId", options.JobId or "")
	rawset(game, "GetService", function(_, name)
		local service = services[name]
		assert(service, "Harness: service not faked: " .. name)
		return service
	end)
	rawset(game, "BindToClose", function(_, fn)
		table.insert(closeHandlers, fn)
	end)

	local env
	local function requireNode(node)
		assert(type(node) == "table" and rawget(node, "_source"), "require: not a ModuleScript")
		local cached = moduleCache[node]
		if cached ~= nil then
			return cached.value
		end
		local source = fs.readFile(rawget(node, "_source"))
		local chunk = luau.load(source, { debugName = rawget(node, "_source"), environment = setmetatable({ script = node }, { __index = env }), injectGlobals = false })
		local value = chunk()
		moduleCache[node] = { value = value }
		return value
	end

	-- UserSettings(): the player's own Roblox settings. Only the graphics
	-- level is modelled; options.SavedQuality = "QualityLevel3" etc.
	local userGameSettings = { SavedQualityLevel = FakeEnum.SavedQualitySetting[options.SavedQuality or "Automatic"] }
	self.userGameSettings = userGameSettings

	env = {
		UserSettings = function()
			return {
				GetService = function(_, name)
					assert(name == "UserGameSettings", "UserSettings: only UserGameSettings is modelled")
					return userGameSettings
				end,
			}
		end,
		print = print, pairs = pairs, ipairs = ipairs, next = next, type = type,
		typeof = function(value)
			if type(value) == "table" then
				if rawget(value, "_props") then
					return "Instance"
				end
				local kind = rawget(value, "_type")
				if kind then
					return kind
				end
			end
			return typeof(value)
		end,
		tostring = tostring, tonumber = tonumber, select = select, error = error, assert = assert,
		pcall = pcall, xpcall = xpcall, setmetatable = setmetatable, getmetatable = getmetatable,
		rawget = rawget, rawset = rawset, rawequal = rawequal, unpack = unpack,
		table = table, math = math, string = string, os = os, utf8 = utf8, coroutine = coroutine,
		bit32 = bit32, buffer = buffer,
		game = game,
		workspace = Workspace,
		debug = debug,
		task = guardedTask,
		require = requireNode,
		warn = function(...)
			local parts = table.pack(...)
			for i = 1, parts.n do
				parts[i] = tostring(parts[i])
			end
			table.insert(self.warnings, table.concat(parts, " "))
			if not options.Quiet then
				print("[warn]", ...)
			end
		end,
		Instance = { new = function(className)
			local inst = newInstance(className)
			if className == "ScreenGui" then
				local viewport = options.Viewport or Datatypes.Vector2.new(1280, 720)
				inst.AbsoluteSize = viewport
				inst.AbsolutePosition = Datatypes.Vector2.new(0, 0)
				local safe = options.SafeInsets
				if safe then
					-- Roblox's top bar and the device's notch shrink ScreenGuis that
					-- respect them: CoreUISafeInsets (the default) avoids both,
					-- DeviceSafeInsets (or IgnoreGuiInset) only the notch, None neither.
					local function refit(gui)
						local mode = gui.ScreenInsets and gui.ScreenInsets.Name or "CoreUISafeInsets"
						local top, bottom, left, right = 0, 0, 0, 0
						if mode == "CoreUISafeInsets" and gui.IgnoreGuiInset ~= true then
							top, bottom, left, right = safe.Top or 0, safe.Bottom or 0, safe.Left or 0, safe.Right or 0
						elseif mode ~= "None" then
							top, bottom, left, right = safe.DeviceTop or 0, safe.Bottom or 0, safe.Left or 0, safe.Right or 0
						end
						local size = Datatypes.Vector2.new(viewport.X - left - right, viewport.Y - top - bottom)
						if size.X ~= gui.AbsoluteSize.X or size.Y ~= gui.AbsoluteSize.Y then
							gui.AbsolutePosition = Datatypes.Vector2.new(left, top)
							gui.AbsoluteSize = size
						end
					end
					rawset(inst, "_onSet", function(gui, key)
						if key == "ScreenInsets" or key == "IgnoreGuiInset" then
							refit(gui)
						end
					end)
					refit(inst)
				end
			end
			return inst
		end },
		Random = FakeRandom,
		Enum = FakeEnum,
	}
	for name, lib in pairs(Datatypes) do
		env[name] = lib
	end

	function self.require(path: string)
		local node = game
		for part in path:gmatch("[^%.]+") do
			node = node:WaitForChild(part)
		end
		return requireNode(node)
	end

	-- Runs a Script/LocalScript node (e.g. "ServerScriptService.Server.Main").
	function self.run(path: string)
		local node = game
		for part in path:gmatch("[^%.]+") do
			node = node:WaitForChild(part)
		end
		local source = fs.readFile(rawget(node, "_source"))
		local chunk = luau.load(source, { debugName = rawget(node, "_source"), environment = setmetatable({ script = node }, { __index = env }), injectGlobals = false })
		chunk()
	end

	-- Makes this harness a client for `player`: creates LocalPlayer + PlayerGui.
	function self.makeLocalPlayer(userId: number, name: string)
		local player = newInstance("Player", name)
		rawset(player, "UserId", userId)
		player.DisplayName = name
		player.Parent = PlayersService
		newInstance("PlayerGui", "PlayerGui").Parent = player
		PlayersService.LocalPlayer = player
		return player
	end

	-- Another player as seen from this client (for multiplayer UI tests).
	function self.addOtherPlayer(userId: number, name: string)
		local player = newInstance("Player", name)
		rawset(player, "UserId", userId)
		player.DisplayName = name
		player.Parent = PlayersService
		PlayersService.PlayerAdded:Fire(player)
		return player
	end

	function self.addPlayer(userId: number, name: string)
		local player = newInstance("Player", name)
		rawset(player, "UserId", userId)
		player.DisplayName = name
		player.Parent = PlayersService
		PlayersService.PlayerAdded:Fire(player)
		return player
	end

	-- Gives a player a character standing at `position` (Vector3).
	function self.spawnCharacter(player, position)
		local old = player.Character
		if old then
			old:Destroy()
		end
		local rig = makeRig(player.Name)
		rig.Parent = Workspace
		rig:PivotTo(Math3D.CFrame.new(position or Math3D.Vector3.new(0, 3, 0)))
		player.Character = rig
		player.CharacterAdded:Fire(rig)
		return rig
	end

	--[[
		Every handler still connected to something that lives on, for leak
		checks: events of instances still in the game (destroyed ones are
		disconnected, as in Roblox), the services, CollectionService's tag
		signals and the Signals that loaded modules expose (Module.Field).
		Returns { [label] = count }, total.
	]]
	function self.connections()
		local report, total = {}, 0
		local function add(label: string, n: number)
			if n > 0 then
				report[label] = (report[label] or 0) + n
				total += n
			end
		end
		local function isEvent(value)
			return type(value) == "table" and type(rawget(value, "_handlerCount")) == "function"
		end
		local function scanInstance(inst)
			local name = if inst == DataModel then "game" else inst:GetFullName()
			for key, event in pairs(rawget(inst, "_events")) do
				add(name .. "." .. key, event:_handlerCount())
			end
			for key, event in pairs(rawget(inst, "_signals")) do
				add(name .. ":Changed(" .. key .. ")", event:_handlerCount())
			end
			for key, value in pairs(rawget(inst, "_props")) do
				if isEvent(value) then
					add(name .. "." .. key, value:_handlerCount())
				end
			end
		end
		scanInstance(DataModel)
		for _, inst in ipairs(DataModel:GetDescendants()) do
			scanInstance(inst)
		end
		for serviceName, service in pairs(services) do
			if type(service) == "table" and rawget(service, "_props") == nil then
				for key, value in pairs(service) do
					if isEvent(value) then
						add(serviceName .. "." .. key, value:_handlerCount())
					end
				end
			end
		end
		for tag, event in pairs(tagSignals) do
			add("CollectionService:" .. tag, event:_handlerCount())
		end
		for node, cached in pairs(moduleCache) do
			local value = cached.value
			if type(value) == "table" then
				for key, field in pairs(value) do
					if type(field) == "table" and type(rawget(field, "_handlers")) == "table" then
						add(node.Name .. "." .. tostring(key), #rawget(field, "_handlers"))
					end
				end
			end
		end
		return report, total
	end

	-- Like Roblox: PlayerRemoving fires, the player leaves, and their
	-- character is destroyed.
	function self.removePlayer(player)
		PlayersService.PlayerRemoving:Fire(player)
		player.Parent = nil
		local character = player.Character
		if character then
			character:Destroy()
		end
	end

	function self.close()
		for _, fn in ipairs(closeHandlers) do
			fn()
		end
	end

	function self.remote(name: string)
		return ReplicatedStorage:WaitForChild("Remotes"):WaitForChild(name)
	end

	-- Clears every remote's log of what was sent (tests read them; the logs
	-- also keep the players they were sent to alive, which a leak check must
	-- not count).
	function self.forgetRemoteLogs()
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		for _, remote in ipairs(if remotes then remotes:GetChildren() else {}) do
			if type(remote.Fired) == "table" then
				table.clear(remote.Fired)
			end
		end
	end

	self.game = game
	self.env = env
	return self
end

-- Wires a client harness's remotes to a server harness as `serverPlayer`.
-- Arguments and results are deep-copied, like real remotes serialise them.
local function copy(v)
	if type(v) ~= "table" then
		return v
	end
	local c = {}
	for k, x in pairs(v) do
		c[k] = copy(x)
	end
	return c
end
-- Stand-in for Roblox replication: copies server.workspace[name] into the
-- client's workspace (replacing the old copy) and announces its tags.
function Harness.replicate(server, client, name)
	local source = server.workspace:FindFirstChild(name)
	assert(source, "replicate: server has no workspace." .. tostring(name))
	local old = client.workspace:FindFirstChild(name)
	if old then
		old:Destroy()
	end
	local copy = source:Clone()
	copy.Parent = client.workspace
	client.announceTags(copy)
	return copy
end

-- `latency` (seconds, optional): a round trip's delay, half each way, so a
-- test sees the races a real network has (a reply arriving after the next tap).
function Harness.bridge(server, client, serverPlayer, latency: number?)
	local serverFolder = server.game.ReplicatedStorage:WaitForChild("Remotes")
	local folder = newInstance("Folder", "Remotes")
	for _, remote in ipairs(serverFolder:GetChildren()) do
		local proxy = newInstance(remote.ClassName, remote.Name)
		if remote.ClassName == "RemoteFunction" then
			proxy.InvokeServer = function(_, ...)
				local args = copy(table.pack(...))
				if latency then
					task.wait(latency / 2)
				end
				local results = table.pack(remote.OnServerInvoke(serverPlayer, table.unpack(args, 1, args.n)))
				local out = copy(results)
				if latency then
					task.wait(latency / 2)
				end
				return table.unpack(out, 1, results.n)
			end
		else
			-- Several clients can be bridged to one server (multiplayer tests).
			remote.Bridges = remote.Bridges or {}
			remote.Bridges[serverPlayer] = proxy
			remote.Latency = remote.Latency or {}
			remote.Latency[serverPlayer] = latency
			remote.Bridge = function(target, ...)
				local clientProxy = remote.Bridges[target]
				if clientProxy then
					local args = copy(table.pack(...))
					local delay = remote.Latency[target]
					if delay then
						task.delay(delay / 2, function()
							clientProxy.OnClientEvent:Fire(table.unpack(args, 1, args.n))
						end)
					else
						clientProxy.OnClientEvent:Fire(table.unpack(args, 1, args.n))
					end
				end
			end
		end
		proxy.Parent = folder
	end
	folder.Parent = client.game.ReplicatedStorage
end

-- A menu screen by name (CYL_Main.Root.<name>), also while it fades: then
-- it sits inside a CanvasGroup of the same name (UILib/Anim.FadeFrame).
--[[
	Luau has no collectgarbage("collect"), so this makes garbage until the
	collector has run enough for `done()` to be true (e.g. a weak table has
	emptied), or `seconds` pass. Returns whether done() became true.
]]
function Harness.collectGarbage(done: () -> boolean, seconds: number?): boolean
	local deadline = os.clock() + (seconds or 20)
	while os.clock() < deadline do
		if done() then
			return true
		end
		for _ = 1, 200000 do
			local _ = { 1, 2, 3 }
		end
		task.wait()
	end
	return done()
end

function Harness.screen(gui, name: string)
	local found = gui.CYL_Main.Root:FindFirstChild(name)
	if found and found:GetAttribute("CYL_Fade") then
		return found:FindFirstChild(name)
	end
	return found
end

-- Finds the first descendant matching a predicate.
function Harness.find(root, predicate)
	for _, d in ipairs(root:GetDescendants()) do
		if predicate(d) then
			return d
		end
	end
	return nil
end

-- ===== Tiny test runner =====
local results = { passed = 0, failed = 0, failures = {} }
local cleanups: { () -> () }? = nil

-- Inside a test: runs `fn` when the test ends, whether it passed or failed,
-- so a failed check can't leave a fake fault switched on for later tests.
function Harness.cleanup(fn: () -> ())
	assert(cleanups, "H.cleanup only works inside a test")
	table.insert(cleanups, fn)
end

function Harness.test(name: string, fn: () -> ())
	local outer = cleanups
	cleanups = {}
	local ok, err = pcall(fn)
	local mine = cleanups :: { () -> () }
	cleanups = outer
	for i = #mine, 1, -1 do
		local cleaned, cleanupErr = pcall(mine[i])
		if not cleaned and ok then
			ok, err = false, "cleanup failed: " .. tostring(cleanupErr)
		end
	end
	if ok then
		results.passed += 1
		print("  ✓ " .. name)
	else
		results.failed += 1
		table.insert(results.failures, name .. ": " .. tostring(err))
		print("  ✗ " .. name .. "\n      " .. tostring(err))
	end
end

-- Runs one spec file. If a step outside its tests fails, the rest of that
-- file is skipped and counted as one failure, and the other files still run.
-- (Without this, the simulated servers' background loops would keep the
-- process alive and the run would hang instead of reporting the error.)
function Harness.runSpec(name: string, spec: (any) -> ())
	local ok, err = xpcall(spec, debug.traceback, Harness)
	if not ok then
		results.failed += 1
		table.insert(results.failures, name .. " stopped early: " .. tostring(err))
		print(("  ✗ %s stopped early: a step outside its tests failed\n      %s"):format(name, tostring(err)))
	end
end

-- Prints the totals and ends the process, even with background loops running.
function Harness.finish()
	print(("\n%d passed, %d failed"):format(results.passed, results.failed))
	process.exit(if results.failed == 0 then 0 else 1)
end

function Harness.section(name: string)
	print("\n" .. name)
end

function Harness.eq(actual, expected, label: string?)
	if actual ~= expected then
		error(("%sexpected %s, got %s"):format(label and (label .. ": ") or "", tostring(expected), tostring(actual)), 2)
	end
end

function Harness.ok(value, label: string?)
	if not value then
		error((label or "assertion") .. " failed", 2)
	end
end

function Harness.near(actual, expected, tolerance, label: string?)
	if math.abs(actual - expected) > tolerance then
		error(("%sexpected ~%s, got %s"):format(label and (label .. ": ") or "", tostring(expected), tostring(actual)), 2)
	end
end

Harness.results = results
return Harness
