--[[
	Anim  (StarterPlayerScripts.Client.UILib.Anim)
	Tween helpers that respect the "Reduce animations" setting: when reduced,
	properties are set instantly and looping/decorative motion is skipped.
]]

local TweenService = game:GetService("TweenService")

local Anim = {}
Anim.Reduced = false

local fadeTokens = setmetatable({}, { __mode = "k" })

function Anim.Tween(inst: Instance, props: { [string]: any }, time: number?, style: Enum.EasingStyle?, direction: Enum.EasingDirection?)
	if Anim.Reduced or time == 0 then
		for key, value in pairs(props) do
			(inst :: any)[key] = value
		end
		return nil
	end
	local tween = TweenService:Create(inst, TweenInfo.new(time or 0.25, style or Enum.EasingStyle.Quint, direction or Enum.EasingDirection.Out), props)
	tween:Play()
	return tween
end

function Anim.Await(tween)
	if tween and tween.PlaybackState ~= Enum.PlaybackState.Completed then
		tween.Completed:Wait()
	end
end

-- A UIScale named "AnimScale" used for pop/press effects without touching Size.
function Anim.Scale(inst: Instance): UIScale
	local scale = inst:FindFirstChild("AnimScale")
	if not scale then
		scale = Instance.new("UIScale")
		scale.Name = "AnimScale"
		scale.Parent = inst
	end
	return scale :: UIScale
end

function Anim.Pop(inst: Instance, from: number?, time: number?)
	local scale = Anim.Scale(inst)
	if Anim.Reduced then
		scale.Scale = 1
		return nil
	end
	scale.Scale = from or 0.85
	return Anim.Tween(scale, { Scale = 1 }, time or 0.35, Enum.EasingStyle.Back)
end

-- Fades a CanvasGroup in/out and toggles Visible. Safe to call repeatedly.
function Anim.Fade(group: CanvasGroup, visible: boolean, time: number?)
	local token = (fadeTokens[group] or 0) + 1
	fadeTokens[group] = token
	if visible then
		group.Visible = true
		if not Anim.Reduced then
			group.GroupTransparency = 1
		end
		return Anim.Tween(group, { GroupTransparency = 0 }, time or 0.25)
	end
	local tween = Anim.Tween(group, { GroupTransparency = 1 }, time or 0.2)
	if tween then
		tween.Completed:Connect(function()
			if fadeTokens[group] == token then
				group.Visible = false
			end
		end)
	else
		group.Visible = false
	end
	return tween
end

--[[
	Fades a plain Frame (and everything in it) in or out and toggles Visible.
	Only while the fade runs is the frame held inside a CanvasGroup (with the
	same name, attribute CYL_Fade); afterwards it goes back to its parent and
	the CanvasGroup is destroyed. A CanvasGroup draws its contents into a
	texture of its own, redrawn whenever anything inside changes, so keeping
	full-screen ones around (a screen with a typewriter, say) costs phones a
	lot. Safe to call repeatedly; a newer call takes over.
]]
local held = setmetatable({}, { __mode = "k" }) -- frame -> { Group, Size, Position, AnchorPoint }

local function release(frame: GuiObject)
	local holding = held[frame]
	if not holding then
		return
	end
	held[frame] = nil
	if frame.Parent == holding.Group then
		frame.Parent = holding.Group.Parent
		frame.Size, frame.Position, frame.AnchorPoint = holding.Size, holding.Position, holding.AnchorPoint
	end
	holding.Group:Destroy()
end

local function hold(frame: GuiObject, from: number): CanvasGroup
	local existing = held[frame]
	if existing then
		return existing.Group
	end
	local group = Instance.new("CanvasGroup")
	group.Name = frame.Name
	group:SetAttribute("CYL_Fade", true)
	group.BackgroundTransparency = 1
	group.BorderSizePixel = 0
	group.Size, group.Position, group.AnchorPoint = frame.Size, frame.Position, frame.AnchorPoint
	group.ZIndex, group.LayoutOrder = frame.ZIndex, frame.LayoutOrder
	group.GroupTransparency = from
	group.Parent = frame.Parent
	held[frame] = { Group = group, Size = frame.Size, Position = frame.Position, AnchorPoint = frame.AnchorPoint }
	frame.Size, frame.Position, frame.AnchorPoint = UDim2.fromScale(1, 1), UDim2.new(), Vector2.zero
	frame.Parent = group
	return group
end

function Anim.FadeFrame(frame: GuiObject, visible: boolean, time: number?)
	local token = (fadeTokens[frame] or 0) + 1
	fadeTokens[frame] = token
	if Anim.Reduced or frame.Parent == nil then
		release(frame)
		frame.Visible = visible
		return nil
	end
	if not visible and not frame.Visible and not held[frame] then
		return nil -- already hidden
	end
	if visible and not frame.Visible then
		frame.Visible = true
		release(frame)
		hold(frame, 1)
	end
	local group = hold(frame, 0)
	local tween = Anim.Tween(group, { GroupTransparency = if visible then 0 else 1 }, time or (if visible then 0.25 else 0.2))
	local function finish()
		if fadeTokens[frame] == token then
			if not visible then
				frame.Visible = false
			end
			release(frame)
		end
	end
	if tween then
		tween.Completed:Connect(finish)
	else
		finish()
	end
	return tween
end

-- The frame itself if it isn't fading, or the CanvasGroup holding it while it fades.
function Anim.Holder(frame: GuiObject): GuiObject
	local holding = held[frame]
	return if holding then holding.Group else frame
end

-- Small wobble (rotation, so it also works inside layouts), e.g. for a locked choice.
function Anim.Shake(inst: GuiObject)
	if Anim.Reduced then
		return
	end
	task.spawn(function()
		for _, angle in ipairs({ 3, -3, 2, -2, 1, 0 }) do
			Anim.Tween(inst, { Rotation = angle }, 0.05, Enum.EasingStyle.Linear)
			task.wait(0.05)
		end
		inst.Rotation = 0
	end)
end

--[[
	Counts a number shown in a label from `from` up (or down) to `to`, so a
	change is seen happening: Anim.Count(label, 120, 450, Format.Money).
	`format(n)` turns the number into the label's text (n is rounded). A new
	count on the same label replaces the one running. With "Reduce
	animations", with no previous number, or once the label is gone, the
	final text is set at once.
]]
local counters = setmetatable({}, { __mode = "k" }) -- [label] = NumberValue being tweened

function Anim.Count(label: TextLabel, from: number?, to: number, format: (number) -> string, time: number?)
	local running = counters[label]
	if running then
		counters[label] = nil
		running:Destroy()
	end
	if Anim.Reduced or from == nil or from == to or label.Parent == nil then
		label.Text = format(to)
		return nil
	end
	local value = Instance.new("NumberValue")
	value.Value = from
	counters[label] = value
	value:GetPropertyChangedSignal("Value"):Connect(function()
		if counters[label] == value then
			label.Text = format(math.floor(value.Value + 0.5))
		end
	end)
	local tween = TweenService:Create(value, TweenInfo.new(time or 0.6, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), { Value = to })
	tween.Completed:Connect(function()
		if counters[label] == value then
			counters[label] = nil
			label.Text = format(to)
			value:Destroy()
		end
	end)
	label.Text = format(from)
	tween:Play()
	return tween
end

--[[
	Repeating back-and-forth tween for ambient motion (skipped when reduced).
	Returns a stop() function. Loops are remembered so that turning "Reduce
	animations" on stops the ones already running (the menu backdrop starts
	before saved settings load) and turning it off starts them again.
]]
local loops = {} -- [loop] = true: { Inst, Props, Time, Tween? }

local function startLoop(loop)
	loop.Tween = TweenService:Create(loop.Inst, TweenInfo.new(loop.Time, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true), loop.Props)
	loop.Tween:Play()
end

local function stopLoop(loop)
	if loop.Tween then
		loop.Tween:Cancel()
		loop.Tween = nil
	end
end

-- Forgets loops whose instance was destroyed (a finished reveal).
local function prune()
	for loop in pairs(loops) do
		if loop.Inst.Parent == nil then
			loops[loop] = nil
		end
	end
end

function Anim.Loop(inst: Instance, props: { [string]: any }, time: number)
	prune()
	local loop = { Inst = inst, Props = props, Time = time }
	loops[loop] = true
	if not Anim.Reduced then
		startLoop(loop)
	end
	return function()
		loops[loop] = nil
		stopLoop(loop)
	end
end

-- The "Reduce animations" setting.
function Anim.SetReduced(reduced: boolean)
	Anim.Reduced = reduced
	prune()
	for loop in pairs(loops) do
		if reduced then
			stopLoop(loop)
		elseif not loop.Tween then
			startLoop(loop)
		end
	end
end

-- How many ambient loops are moving right now (for tests).
function Anim.ActiveLoops(): number
	prune()
	local count = 0
	for loop in pairs(loops) do
		if loop.Tween then
			count += 1
		end
	end
	return count
end

return Anim
