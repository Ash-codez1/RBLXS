--[[
	UIController  (StarterPlayerScripts.Client.Controllers.UIController)
	Owns the ScreenGuis, responsive scaling, the screen router and modals.

	Responsive scaling: all UI is designed in "virtual pixels". We pick a design
	resolution for the device shape (landscape / phone-landscape / portrait),
	compute scale = min(screen / design) × the player's UI Scale setting, and
	apply it with a UIScale. Root frames are sized in virtual pixels, so text
	and touch targets stay readable on phones and crisp on 4K monitors.

	Screens:
	  local frame = UIController.NewScreen("Menu", { Back = nil, OnOpen = fn, OnClose = fn, Backdrop = true })
	  UIController.Show("Menu", ...)      -- fades the old screen out, new one in
	  UIController.Back()                 -- previous screen (gamepad B does this)
	  UIController.Confirm({ Title, Text, ConfirmText, CancelText, Danger }) -> boolean (yields)
	Gamepad selection:
	  UIController.Focus(control)                     -- select it (or return to it after an open panel)
	  UIController.PushFocusRegion(root, default?) -> release()  -- a panel/reveal owns the selection
	Layout:
	  UIController.GetVirtualSize() -> Vector2,  UIController.IsNarrow() -> boolean
	  UIController.LayoutChanged:Connect(fn(virtualSize, isNarrow))
]]

local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Signal = require(ReplicatedStorage:WaitForChild("Shared").Util.Signal)
local UILib = script.Parent.Parent:WaitForChild("UILib")
local Theme = require(UILib.Theme)
local Create = require(UILib.Create)
local Anim = require(UILib.Anim)
local Components = require(UILib.Components)

local UIController = {}
UIController.Priority = 1

UIController.LayoutChanged = Signal.new()
UIController.ScreenChanged = Signal.new()

local mainGui: ScreenGui
local overlayGui: ScreenGui
local backdropGui: ScreenGui
local root: Frame
local overlay: Frame
local backdrop: Frame
local scales: { UIScale } = {}

local userScale = 1
local currentScale = 1
local virtualSize = Theme.DesignLandscape
local narrow = false

local screens: { [string]: any } = {}
local current: string? = nil
local history: { string } = {}
local modalOpen = false
local navigatingBack = false

-- ===== Scaling =====
local lastLayoutKey = ""
local function computeLayout()
	local absolute = mainGui.AbsoluteSize
	if absolute.X < 2 or absolute.Y < 2 then
		return
	end
	local design
	if absolute.Y > absolute.X then
		design = Theme.DesignPortrait
	elseif absolute.Y < 500 then
		design = Theme.DesignCompact
	else
		design = Theme.DesignLandscape
	end
	local fit = math.min(absolute.X / design.X, absolute.Y / design.Y)
	if UserInputService.TouchEnabled then
		-- Phones: a smaller virtual screen rather than buttons too small to tap.
		fit = math.max(fit, Theme.TouchMinScale)
	end
	local scale = math.clamp(fit * userScale, 0.4, 3)
	if scale > fit then
		-- Enlarging is limited by the screen's width (a small phone stays at
		-- least Theme.MinVirtualWidth wide), but never below the normal size.
		scale = math.max(fit, math.min(scale, absolute.X / Theme.MinVirtualWidth))
	end
	currentScale = scale
	virtualSize = Vector2.new(math.floor(absolute.X / scale), math.floor(absolute.Y / scale))
	narrow = virtualSize.X < Theme.NarrowWidth

	for _, s in ipairs(scales) do
		s.Scale = scale
	end
	root.Size = UDim2.fromOffset(virtualSize.X, virtualSize.Y)
	overlay.Size = UDim2.fromOffset(virtualSize.X, virtualSize.Y)
	-- Screens rebuild on LayoutChanged, so only fire it when something moved.
	local key = ("%.4f|%d|%d"):format(scale, virtualSize.X, virtualSize.Y)
	if key == lastLayoutKey then
		return
	end
	lastLayoutKey = key
	UIController.LayoutChanged:Fire(virtualSize, narrow)
end

function UIController.GetVirtualSize(): Vector2
	return virtualSize
end

-- The UIScale currently applied to virtual-pixel layouts.
function UIController.GetScale(): number
	return currentScale
end

-- The part of the screen clear of the notch and Roblox's own buttons, in
-- screen pixels (what CYL_Main fills): position, size.
function UIController.GetSafeArea(): (Vector2?, Vector2?)
	if not mainGui then
		return nil, nil
	end
	return mainGui.AbsolutePosition, mainGui.AbsoluteSize
end

function UIController.IsNarrow(): boolean
	return narrow
end

function UIController.SetUserScale(value: number)
	userScale = math.clamp(value, 0.75, 1.25)
	if mainGui then
		computeLayout()
	end
end

function UIController.GetRoot()
	return root
end

function UIController.GetOverlay()
	return overlay
end

function UIController.UsingGamepad(): boolean
	local last = UserInputService:GetLastInputType()
	return UserInputService.GamepadEnabled and (last.Name:find("Gamepad") ~= nil)
end

-- ===== Gamepad selection =====
--[[
	With a gamepad, GuiService.SelectedObject is what A presses. Roblox can
	leave it on a control that has been hidden or destroyed, so the game
	keeps it somewhere sensible itself:
	  * Focus regions (a panel, a question, a Life Reveal) own the selection
	    while they're open and hand it back when they close. Focus() never
	    selects anything underneath one; it becomes where the selection
	    returns to instead.
	  * A screen that opens focuses its DefaultFocus, or its first control.
	  * When the selected control is rebuilt or hidden, the selection moves
	    to the control with the same name where it was, or the nearest one.
	Exploring with nothing selected is left alone: the thumbstick walks.
]]
local focusRegions = {} -- stack of { Root, Default, Return }; the top one owns the selection
local remembered = nil -- where the last good selection was: { Object, Names, Indexes, Ancestors }

-- Selectable, and on screen: every GuiObject on the way up Visible, in an enabled ScreenGui.
local function shownNow(obj: Instance?): boolean
	local node = obj
	while node do
		if node:IsA("GuiObject") then
			if (node :: GuiObject).Visible == false then
				return false
			end
		elseif node:IsA("LayerCollector") then
			return (node :: ScreenGui).Enabled ~= false and node.Parent ~= nil
		end
		node = node.Parent
	end
	return false
end

local function canSelect(obj: Instance): boolean
	if obj:IsA("GuiButton") then
		return (obj :: GuiButton).Selectable ~= false
	end
	return obj:IsA("GuiObject") and (obj :: GuiObject).Selectable == true
end

local function inside(obj: Instance, roots): boolean
	for _, r in ipairs(roots) do
		if obj == r or obj:IsDescendantOf(r) then
			return true
		end
	end
	return false
end

-- The first control in reading order (lists in LayoutOrder), passing over
-- Back / Close / disabled buttons and text boxes unless there's nothing else.
local function firstControl(container: Instance): GuiObject?
	local fallback = nil
	local function visit(node: Instance): GuiObject?
		local children = node:GetChildren()
		if node:FindFirstChildOfClass("UIListLayout") or node:FindFirstChildOfClass("UIGridLayout") then
			local index = {}
			for i, child in ipairs(children) do
				index[child] = i
			end
			table.sort(children, function(a, b)
				local la = if a:IsA("GuiObject") then (a :: GuiObject).LayoutOrder or 0 else 0
				local lb = if b:IsA("GuiObject") then (b :: GuiObject).LayoutOrder or 0 else 0
				if la ~= lb then
					return la < lb
				end
				return index[a] < index[b]
			end)
		end
		for _, child in ipairs(children) do
			if child:IsA("GuiObject") and (child :: GuiObject).Visible ~= false then
				if canSelect(child) then
					if child.Name == "Back" or child.Name == "Close" or child:GetAttribute("Disabled") or not child:IsA("GuiButton") then
						fallback = fallback or child
					else
						return child :: GuiObject
					end
				end
				local found = visit(child)
				if found then
					return found
				end
			end
		end
		return nil
	end
	return visit(container) or fallback
end

-- What owns the selection now: the top focus region, or the screen (plus
-- the overlay's tips and prompt cards).
local function activeRoots()
	local top = focusRegions[#focusRegions]
	if top then
		return { top.Root }, top
	end
	local screen = current and screens[current]
	return if screen then { screen.Frame, overlay } else { overlay }, nil
end

local function remember(obj: Instance, roots)
	if remembered and remembered.Object == obj then
		return
	end
	local names, indexes, ancestors = {}, {}, {}
	local node = obj
	while node and node.Parent do
		local parent = node.Parent
		local nth = 0
		for _, sibling in ipairs(parent:GetChildren()) do
			if sibling.Name == node.Name then
				nth += 1
			end
			if sibling == node then
				break
			end
		end
		table.insert(names, node.Name)
		table.insert(indexes, nth)
		table.insert(ancestors, parent)
		if table.find(roots, parent) then
			break
		end
		node = parent
	end
	remembered = { Object = obj, Names = names, Indexes = indexes, Ancestors = ancestors }
end

local function nthChild(parent: Instance, name: string, nth: number): Instance?
	local count, last = 0, nil
	for _, child in ipairs(parent:GetChildren()) do
		if child.Name == name then
			count += 1
			last = child
			if count == nth then
				return child
			end
		end
	end
	return last
end

-- After the selected control was rebuilt or hidden: the same control where
-- it was, or the nearest one in what's left of its container.
local function replacement(roots): GuiObject?
	local memo = remembered
	if not memo then
		return nil
	end
	for i, ancestor in ipairs(memo.Ancestors) do
		if shownNow(ancestor) and inside(ancestor, roots) then
			local node: Instance? = ancestor
			for j = i, 1, -1 do
				node = node and nthChild(node, memo.Names[j], memo.Indexes[j])
			end
			if node and node:IsA("GuiObject") and shownNow(node) and canSelect(node) then
				return node :: GuiObject
			end
			if not table.find(roots, ancestor) then
				local nearest = firstControl(ancestor)
				if nearest then
					return nearest
				end
			end
		end
	end
	return nil
end

local function defaultFor(region): GuiObject?
	if region then
		local target = region.Default and region.Default()
		if target and shownNow(target) then
			return target
		end
		return firstControl(region.Root)
	end
	local screen = current and screens[current]
	if not screen then
		return nil
	end
	local target = screen.DefaultFocus and screen.DefaultFocus()
	if target and shownNow(target) and target:IsDescendantOf(screen.Frame) then
		return target
	end
	return firstControl(screen.Frame)
end

-- Puts the selection right if it's gone, hidden or under a region.
local function keepSelection()
	if not UIController.UsingGamepad() then
		return
	end
	local roots, region = activeRoots()
	local selected = GuiService.SelectedObject
	if selected and shownNow(selected) and inside(selected, roots) then
		remember(selected, roots)
		return
	end
	local target = replacement(roots)
	if not target and not (region == nil and current == "Explore") then
		target = defaultFor(region)
	end
	if target ~= selected then
		GuiService.SelectedObject = target
		if target then
			remember(target, roots)
		end
	end
end
UIController._keepSelection = keepSelection -- tests run it without waiting for the timer

-- Moves gamepad selection to `target` when a gamepad is in use. Under an
-- open region (a panel over the screen), it's where the selection goes back
-- to when the region closes.
function UIController.Focus(target: GuiObject?)
	if not target or not UIController.UsingGamepad() then
		return
	end
	local roots = activeRoots()
	if inside(target, roots) then
		GuiService.SelectedObject = target
		remember(target, roots)
		return
	end
	for level = #focusRegions, 1, -1 do
		local below = focusRegions[level - 1]
		local belowRoots = if below then { below.Root } else nil
		if not belowRoots then
			local screen = current and screens[current]
			belowRoots = if screen then { screen.Frame, overlay } else { overlay }
		end
		if inside(target, belowRoots) then
			focusRegions[level].Return = target
			return
		end
	end
end

--[[
	Gives `root` the gamepad selection until the returned function is
	called (focusing `default()` or its first control), then hands it back
	to what was selected before, if that's still there.
]]
function UIController.PushFocusRegion(regionRoot: Instance, default: (() -> GuiObject?)?): () -> ()
	local region = { Root = regionRoot, Default = default, Return = GuiService.SelectedObject }
	table.insert(focusRegions, region)
	if UIController.UsingGamepad() then
		GuiService.SelectedObject = defaultFor(region)
	end
	return function()
		local level = table.find(focusRegions, region)
		if not level then
			return
		end
		table.remove(focusRegions, level)
		local above = focusRegions[level]
		if above then
			above.Return = region.Return -- closed from under another region: that one returns here instead
			return
		end
		if not UIController.UsingGamepad() then
			return
		end
		local back = region.Return
		local roots = activeRoots()
		if back and shownNow(back) and inside(back, roots) then
			GuiService.SelectedObject = back
		elseif back == nil and #focusRegions == 0 and current == "Explore" then
			GuiService.SelectedObject = nil -- exploring before it opened: walk again
		else
			GuiService.SelectedObject = defaultFor(focusRegions[#focusRegions])
		end
	end
end

-- ===== Screens =====
function UIController.NewScreen(name: string, options: { [string]: any }?)
	options = options or {}
	-- A plain Frame: it only goes into a CanvasGroup while it fades (Anim.FadeFrame).
	local frame = Create("Frame", {
		Name = name,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ClipsDescendants = true,
		Parent = root,
	})
	screens[name] = {
		Frame = frame,
		Back = options.Back,
		OnOpen = options.OnOpen,
		OnClose = options.OnClose,
		Backdrop = options.Backdrop ~= false,
		DefaultFocus = options.DefaultFocus,
	}
	return frame
end

function UIController.SetScreenOptions(name: string, options: { [string]: any })
	local screen = screens[name]
	for key, value in pairs(options) do
		screen[key] = value
	end
end

function UIController.HasScreen(name: string): boolean
	return screens[name] ~= nil
end

function UIController.Current(): string?
	return current
end

function UIController.Show(name: string, ...)
	local screen = screens[name]
	assert(screen, "UIController.Show: unknown screen " .. name)
	if current == name then
		if screen.OnOpen then
			task.spawn(screen.OnOpen, ...)
		end
		return
	end
	local previous = current and screens[current]
	if previous then
		Anim.FadeFrame(previous.Frame, false, 0.18)
		if previous.OnClose then
			task.spawn(previous.OnClose)
		end
		if not navigatingBack then
			table.insert(history, current :: string)
			if #history > 20 then
				table.remove(history, 1)
			end
		end
	end
	current = name
	backdrop.Visible = screen.Backdrop
	Anim.FadeFrame(screen.Frame, true, 0.28)
	if screen.OnOpen then
		task.spawn(screen.OnOpen, ...)
	end
	if focusRegions[1] then
		focusRegions[1].Return = nil -- the old screen's control isn't coming back
	end
	task.defer(function()
		-- Unless the screen focused something itself, its default (or first) control.
		if current ~= name or #focusRegions > 0 or not UIController.UsingGamepad() then
			return
		end
		local selected = GuiService.SelectedObject
		if not (selected and shownNow(selected) and selected:IsDescendantOf(screen.Frame)) then
			GuiService.SelectedObject = if name == "Explore" then nil else defaultFor(nil)
		end
	end)
	UIController.ScreenChanged:Fire(name)
end

-- Goes to the screen's declared Back target: a screen name, or `true` for
-- "wherever I came from". History is trimmed so it always reflects the path.
function UIController.Back()
	if modalOpen or not current then
		return
	end
	local screen = screens[current]
	local target = if screen.Back == true then history[#history] else screen.Back
	if not target or not screens[target] then
		return
	end
	for i = #history, 1, -1 do
		if history[i] == target then
			for j = #history, i, -1 do
				history[j] = nil
			end
			break
		end
	end
	navigatingBack = true
	UIController.Show(target)
	navigatingBack = false
end

-- ===== Modals =====
-- Dialogs are plain Frames over a dimmed screen: the dim fades in and the
-- panel pops; closing fades the whole dialog out (Anim.FadeFrame).
local DIM = 0.35 -- background transparency of the dim behind a dialog
function UIController.Confirm(options: { [string]: any }): boolean
	if modalOpen then
		return false
	end
	modalOpen = true
	local result = nil

	local dim = Create("Frame", {
		Name = "ConfirmModal",
		BackgroundColor3 = Theme.Color.Black,
		BackgroundTransparency = 1, -- fades in to DIM below
		Size = UDim2.fromScale(1, 1),
		ZIndex = 50,
		Parent = overlay,
	})
	-- Taps outside the dialog never reach the screen behind it; they cancel.
	local blocker = Create("TextButton", { Name = "Blocker", Text = "", BackgroundTransparency = 1, AutoButtonColor = false, Selectable = false, Size = UDim2.fromScale(1, 1), Parent = dim })
	blocker.Activated:Connect(function()
		if result == nil then
			result = false
		end
	end)
	local width = math.min(520, virtualSize.X - 40)
	local panel = Components.Panel({
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Color = Theme.Color.Surface,
		Padding = 24,
		Parent = dim,
	})
	panel.Active = true -- a tap on the dialog itself isn't a tap outside it
	Create.List(Enum.FillDirection.Vertical, 14, Enum.HorizontalAlignment.Center).Parent = panel
	Create.Label({
		Text = options.Title or "Are you sure?",
		FontFace = Theme.Font.Heavy,
		TextSize = Theme.TextSize.H2,
		TextXAlignment = Enum.TextXAlignment.Center,
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
		Parent = panel,
	})
	Create.Label({
		Text = options.Text or "",
		TextColor3 = Theme.Color.TextDim,
		TextXAlignment = Enum.TextXAlignment.Center,
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 2,
		Parent = panel,
	})
	local row = Create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 56), LayoutOrder = 3, Parent = panel })
	Create.List(Enum.FillDirection.Horizontal, 12, Enum.HorizontalAlignment.Center).Parent = row
	local buttonWidth = math.floor((width - 48 - 12) / 2)
	local cancel = Components.Button({
		Text = options.CancelText or "Cancel",
		Style = "Secondary",
		Size = UDim2.fromOffset(buttonWidth, 54),
		LayoutOrder = 1,
		Parent = row,
		OnClick = function()
			result = false
		end,
	})
	Components.Button({
		Text = options.ConfirmText or "Confirm",
		Style = if options.Danger then "Danger" else "Primary",
		Size = UDim2.fromOffset(buttonWidth, 54),
		LayoutOrder = 2,
		Parent = row,
		OnClick = function()
			result = true
		end,
	})
	Anim.Tween(dim, { BackgroundTransparency = DIM }, 0.2)
	Anim.Pop(panel, 0.9)
	local releaseFocus = UIController.PushFocusRegion(dim, function()
		return cancel
	end)
	UIController._modalCancel = function()
		result = false
	end

	while result == nil do
		task.wait()
	end
	UIController._modalCancel = nil
	modalOpen = false
	Anim.FadeFrame(dim, false, 0.15)
	task.delay(0.3, function()
		dim:Destroy()
	end)
	releaseFocus() -- back to what was selected before the question
	return result
end

function UIController.IsModalOpen(): boolean
	return modalOpen
end

--[[
	Panel modal used by the HUD panels (People, Lifestyle, Money, Stats).
	Only one is open at a time. Returns a handle:
	  { Root, Panel, Scroll, Close(), IsOpen() }
	Closes on ✕, on tapping outside, and on gamepad B.
	Options.Protected marks a panel the game mustn't replace by itself (a
	live trade): panels the game opens on its own go through
	OpenPanelWhenFree and wait until it closes.
]]
local currentPanel = nil
local waitingForPanel = {} -- openers queued while panels were held
local panelHolds = {} -- reason -> true while game-opened panels must wait (a playing reveal)

local function panelsHeld(): boolean
	return (currentPanel ~= nil and currentPanel.Protected) or next(panelHolds) ~= nil
end

-- Runs the queued openers once nothing holds them (each re-checks).
local function releaseWaiting()
	if #waitingForPanel == 0 or panelsHeld() then
		return
	end
	local queued = waitingForPanel
	waitingForPanel = {}
	task.defer(function()
		for _, open in ipairs(queued) do
			UIController.OpenPanelWhenFree(open)
		end
	end)
end
function UIController.ClosePanel()
	if currentPanel then
		local handle = currentPanel
		currentPanel = nil
		ContextActionService:UnbindAction("CYL_ClosePanel")
		handle.ReleaseFocus() -- back to what opened it
		Anim.FadeFrame(handle.Root, false, 0.15)
		task.delay(0.25, function()
			handle.Root:Destroy()
		end)
		if handle.OnClose then
			task.spawn(handle.OnClose)
		end
		if handle.Protected then
			releaseWaiting()
		end
	end
end

--[[
	For panels the game opens by itself (a group decision, its result):
	runs `open` now or, while the player is in a protected panel or a hold
	is on (a Life Reveal is playing), once that's over. `open` should check
	it's still wanted. Returns true if it ran now.
]]
function UIController.OpenPanelWhenFree(open: () -> ()): boolean
	if panelsHeld() then
		table.insert(waitingForPanel, open)
		return false
	end
	open()
	return true
end

-- Holds back game-opened panels while `held` (e.g. "Reveal" while one plays).
function UIController.HoldPanels(reason: string, held: boolean)
	panelHolds[reason] = if held then true else nil
	if not held then
		releaseWaiting()
	end
end

function UIController.OpenPanel(options: { [string]: any })
	UIController.ClosePanel()
	local modalRoot = Create("Frame", { Name = options.Name or "PanelModal", BackgroundColor3 = Theme.Color.Black, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 30, Parent = overlay })
	local closer = Create("TextButton", { Name = "Closer", Text = "", AutoButtonColor = false, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Selectable = false, Parent = modalRoot })
	closer.Activated:Connect(UIController.ClosePanel)
	local width = math.min(options.Width or 820, virtualSize.X - 24)
	local height = math.min(options.Height or 660, virtualSize.Y - 24)
	local panel = Components.Panel({ Name = "Panel", Size = UDim2.fromOffset(width, height), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Padding = 20, Parent = modalRoot })
	panel.Active = true -- taps on the panel itself don't fall through to the closer
	Create.Label({ Name = "Title", Text = options.Title or "", FontFace = Theme.Font.Heavy, TextSize = Theme.TextSize.H2, Size = UDim2.new(1, -60, 0, 36), TextTruncate = Enum.TextTruncate.AtEnd, TextWrapped = false, Parent = panel })
	local subtitle = Create.Label({ Name = "Subtitle", Text = options.Subtitle or "", TextColor3 = Theme.Color.TextDim, TextSize = Theme.TextSize.Small, Position = UDim2.fromOffset(0, 38), Size = UDim2.new(1, -60, 0, 22), TextTruncate = Enum.TextTruncate.AtEnd, TextWrapped = false, Parent = panel })
	local close = Components.Button({ Name = "Close", Text = "✕", Style = "Secondary", Size = UDim2.fromOffset(48, 48), AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Parent = panel, OnClick = UIController.ClosePanel })
	local scroll = Create("ScrollingFrame", {
		Name = "Scroll",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, 72),
		Size = UDim2.new(1, 0, 1, -72),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = Theme.Color.Stroke,
		Selectable = false,
		Parent = panel,
	})
	Create.List(Enum.FillDirection.Vertical, 12).Parent = scroll
	Create.Padding(4, 10, 14, 4).Parent = scroll

	local handle = { Root = modalRoot, Panel = panel, Scroll = scroll, Subtitle = subtitle, Close = UIController.ClosePanel, OnClose = options.OnClose, Protected = options.Protected == true }
	function handle.IsOpen()
		return currentPanel == handle
	end
	-- Rebuilds the scrolling contents (keeps scroll position).
	function handle.Clear()
		Create.Clear(scroll)
	end
	currentPanel = handle
	Anim.Tween(modalRoot, { BackgroundTransparency = DIM }, 0.2)
	Anim.Pop(panel, 0.94)
	handle.ReleaseFocus = UIController.PushFocusRegion(modalRoot, function()
		return close
	end)
	ContextActionService:BindActionAtPriority("CYL_ClosePanel", function(_, state)
		if state == Enum.UserInputState.Begin then
			if modalOpen and UIController._modalCancel then
				-- A question asked from the panel ("Buy this?") is on top: B answers it.
				UIController._modalCancel()
			else
				UIController.ClosePanel()
			end
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value, Enum.KeyCode.ButtonB)
	return handle
end

function UIController.CurrentPanel()
	return currentPanel
end

-- ===== Backdrop: gradient + slowly drifting soft circles =====
local function buildBackdrop()
	backdrop = Create("Frame", {
		Name = "Backdrop",
		BackgroundColor3 = Theme.Color.White,
		Size = UDim2.fromScale(1, 1),
		BorderSizePixel = 0,
		Parent = backdropGui,
	}, { Create.Gradient(Theme.Gradient.Backdrop, 120) })
	local gradient = backdrop:FindFirstChildOfClass("UIGradient")
	if gradient then
		Anim.Loop(gradient, { Rotation = 160 }, 12)
	end
	local orbColors = { Theme.Color.Primary, Theme.Color.Accent, Theme.Color.AccentAlt, Theme.Color.PrimaryAlt }
	local rng = Random.new(7)
	for i = 1, 6 do
		local size = rng:NextInteger(180, 420)
		local orb = Create("Frame", {
			Name = "Orb" .. i,
			BackgroundColor3 = orbColors[(i - 1) % #orbColors + 1],
			BackgroundTransparency = 0.86,
			Size = UDim2.fromOffset(size, size),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(rng:NextNumber(0.05, 0.95), rng:NextNumber(0.05, 0.95)),
			Parent = backdrop,
		}, { Create.Corner(Theme.RadiusPill) })
		orb:SetAttribute("Decor", true)
		local target = orb.Position + UDim2.fromScale(rng:NextNumber(-0.08, 0.08), rng:NextNumber(-0.08, 0.08))
		Anim.Loop(orb, { Position = target }, rng:NextNumber(9, 16))
	end
end

-- Menu theme from the shop (Backdrop items). nil restores the default.
function UIController.SetBackdropColors(top: Color3?, bottom: Color3?)
	if not backdrop then
		return
	end
	local gradient = backdrop:FindFirstChildOfClass("UIGradient")
	if gradient then
		gradient.Color = if top and bottom then ColorSequence.new(top, bottom) else Theme.Gradient.Backdrop
	end
end

-- Hides the menus and their backdrop so the 3D world shows through
-- (the Life Reveal's flyover of real places in Lifeville).
function UIController.SetWorldView(on: boolean)
	if backdropGui then
		backdropGui.Enabled = not on
	end
	if mainGui then
		mainGui.Enabled = not on
	end
end

-- True while the 3D world is on screen: exploring (a screen without the
-- menu backdrop) or the Life Reveal's flyover. False while a menu covers it.
function UIController.WorldVisible(): boolean
	if backdropGui and not backdropGui.Enabled then
		return true
	end
	return backdrop ~= nil and not backdrop.Visible
end

function UIController.SetDecorations(enabled: boolean)
	if not backdrop then
		return
	end
	for _, child in ipairs(backdrop:GetChildren()) do
		if child:GetAttribute("Decor") then
			(child :: GuiObject).Visible = enabled
		end
	end
end

-- ===== Lifecycle =====
function UIController.Init()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")

	backdropGui = Create("ScreenGui", {
		Name = "CYL_Backdrop",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ScreenInsets = Enum.ScreenInsets.None,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 1,
		Parent = playerGui,
	})
	mainGui = Create("ScreenGui", {
		Name = "CYL_Main",
		ResetOnSpawn = false,
		ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 5,
		Parent = playerGui,
	})
	overlayGui = Create("ScreenGui", {
		Name = "CYL_Overlay",
		ResetOnSpawn = false,
		ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 20,
		Parent = playerGui,
	})

	root = Create("Frame", { Name = "Root", BackgroundTransparency = 1, Parent = mainGui })
	overlay = Create("Frame", { Name = "Root", BackgroundTransparency = 1, Parent = overlayGui })
	for _, container in ipairs({ root, overlay }) do
		local s = Instance.new("UIScale")
		s.Parent = container
		table.insert(scales, s)
	end
	buildBackdrop()

	mainGui:GetPropertyChangedSignal("AbsoluteSize"):Connect(computeLayout)
	computeLayout()

	-- Gamepad B goes back; modals treat it as Cancel.
	ContextActionService:BindAction("CYL_Back", function(_, state)
		if state ~= Enum.UserInputState.Begin then
			return Enum.ContextActionResult.Pass
		end
		if modalOpen and UIController._modalCancel then
			UIController._modalCancel()
			return Enum.ContextActionResult.Sink
		end
		if current and screens[current].Back then
			UIController.Back()
			return Enum.ContextActionResult.Sink
		end
		return Enum.ContextActionResult.Pass
	end, false, Enum.KeyCode.ButtonB)

	-- Keeps the gamepad selection on something real (a few property reads
	-- five times a second, and only while a gamepad is in use). Where the
	-- player moves it is noted straight away, so a rebuild right after a
	-- press still finds its way back.
	local watched, signal = pcall(function()
		return GuiService:GetPropertyChangedSignal("SelectedObject")
	end)
	if watched and signal then
		signal:Connect(function()
			local selected = GuiService.SelectedObject
			local roots = activeRoots()
			if selected and inside(selected, roots) then
				remember(selected, roots)
			end
		end)
	end
	task.spawn(function()
		local warned = false
		while true do
			task.wait(0.2)
			local ok, err = pcall(keepSelection)
			if not ok and not warned then
				warned = true
				warn("[UI] gamepad selection: " .. tostring(err))
			end
		end
	end)
end

function UIController.Start() end

return UIController
