--[[
	gui_layout: works out where GUI objects end up on screen, the way Roblox's
	layout engine does (simplified), so tests can check phone, tablet and
	console layouts without Roblox.

	Handles what the game uses: UDim2 Size/Position, AnchorPoint,
	SizeConstraint, UIScale, UIPadding, UIListLayout (with Wraps),
	UIGridLayout, UISizeConstraint, AutomaticSize (text size is estimated
	from the font size), ScrollingFrame canvases, ClipsDescendants,
	CanvasGroups, Visible, ScreenGui DisplayOrder and sibling ZIndex.
	Not handled (the game doesn't use them): Rotation, UIAspectRatioConstraint,
	UIPageLayout, UITableLayout, flex items.

	UIScales named "AnimScale" are press/pop effects; they're treated as 1 so
	a check never measures a button mid-bounce (stuck ones are reported by
	GuiLayout.stuckAnimations instead).

	local L = GuiLayout.compute(playerGui, screen)   -- screen = { X, Y, W, H } of the device
	L.rects[inst] -> { X, Y, W, H, VX1, VY1, VX2, VY2, Order, Scroll }
	  X/Y/W/H: the object's box; VX1..VY2: the part that isn't clipped away
	  (empty if fully clipped); Order: draw order (higher is on top);
	  Scroll: the nearest ScrollingFrame it's inside, if any.
	GuiLayout.buttons(L)          -> visible buttons and text boxes
	GuiLayout.topmostAt(L, x, y)  -> the object that would get a tap there
	GuiLayout.publish(L, V2)      -> writes AbsoluteSize/AbsoluteContentSize back
]]

local GuiLayout = {}

local GUI_OBJECT = {
	Frame = true, TextLabel = true, TextButton = true, TextBox = true, ImageLabel = true,
	ImageButton = true, ScrollingFrame = true, CanvasGroup = true, ViewportFrame = true, VideoFrame = true,
}
local INTERACTIVE = { TextButton = true, ImageButton = true, TextBox = true }
local TEXT = { TextLabel = true, TextButton = true, TextBox = true }

local function isGuiObject(inst)
	return GUI_OBJECT[inst.ClassName] == true
end
GuiLayout.isGuiObject = isGuiObject

local function enumName(value, default)
	return if type(value) == "table" and value.Name then value.Name else default
end

local function udim2(value)
	if type(value) == "table" and value.X and value.Y then
		return value.X.Scale or 0, value.X.Offset or 0, value.Y.Scale or 0, value.Y.Offset or 0
	end
	return 0, 100, 0, 100 -- Roblox's default size for a new GuiObject
end

local function udim(value)
	if type(value) == "table" then
		return value.Scale or 0, value.Offset or 0
	end
	return 0, 0
end

local function vec2(value, dx, dy)
	if type(value) == "table" and value.X then
		return value.X, value.Y
	end
	return dx or 0, dy or 0
end

local function childrenOf(inst)
	return rawget(inst, "_children") or {}
end

local function findChildOfClass(inst, className)
	for _, child in ipairs(childrenOf(inst)) do
		if child.ClassName == className then
			return child
		end
	end
	return nil
end

-- The UIScale that scales this object (press/pop "AnimScale" effects count as 1).
local function ownScale(inst)
	for _, child in ipairs(childrenOf(inst)) do
		if child.ClassName == "UIScale" and child.Name ~= "AnimScale" then
			return if type(child.Scale) == "number" then child.Scale else 1
		end
	end
	return 1
end

local function visibleChildren(inst)
	local list = {}
	for i, child in ipairs(childrenOf(inst)) do
		if isGuiObject(child) and child.Visible ~= false then
			table.insert(list, { Inst = child, Index = i })
		end
	end
	return list
end

local function sortByLayoutOrder(items, layout)
	local byName = enumName(layout and layout.SortOrder, "LayoutOrder") == "Name"
	table.sort(items, function(a, b)
		if byName then
			local an, bn = tostring(a.Inst.Name), tostring(b.Inst.Name)
			if an ~= bn then
				return an < bn
			end
		else
			local ao, bo = tonumber(a.Inst.LayoutOrder) or 0, tonumber(b.Inst.LayoutOrder) or 0
			if ao ~= bo then
				return ao < bo
			end
		end
		return a.Index < b.Index
	end)
	return items
end

-- ===== Text size estimate =====
-- Average advance of a character relative to the font size. Good to about 15%
-- for the game's fonts (Builder Sans / Gotham style); emoji are square.
local function charWidth(cp: number, bold: boolean): number
	if cp >= 0x1F000 or (cp >= 0x2600 and cp <= 0x27BF) or (cp >= 0x2B00 and cp <= 0x2BFF) then
		return 1.15
	elseif cp == 0xFE0F or cp == 0x200D then
		return 0 -- emoji variation selector / joiner
	elseif cp == 32 then
		return 0.28
	elseif cp < 128 then
		local c = string.char(cp)
		if c:match("[ijl!|.,:;'`]") then
			return 0.28
		elseif c:match("[ftrI%(%)%[%]{}\"%-]") then
			return 0.38
		elseif c:match("[mwMW@%%]") then
			return if bold then 0.9 else 0.85
		elseif c:match("[A-Z]") then
			return if bold then 0.68 else 0.64
		end
		return if bold then 0.57 else 0.53
	end
	return if bold then 0.6 else 0.56
end

local function stripRichText(text: string): string
	return (text:gsub("<[^>]*>", ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&apos;", "'"))
end

local function isBold(inst): boolean
	local face = inst.FontFace
	local weight = type(face) == "table" and enumName(face.Weight, "Regular") or "Regular"
	return weight == "Bold" or weight == "Heavy" or weight == "ExtraBold" or weight == "Black" or weight == "SemiBold"
end

local function lineWidth(line: string, size: number, bold: boolean): number
	local width = 0
	local okLen = utf8.len(line)
	if okLen then
		for _, cp in utf8.codes(line) do
			width += charWidth(cp, bold) * size
		end
	else
		width = #line * 0.55 * size
	end
	return width
end

-- Estimated TextBounds of `inst` when it may wrap at `maxWidth` (nil = no wrapping).
function GuiLayout.textBounds(inst, maxWidth: number?): (number, number)
	local text = inst.Text
	if type(text) ~= "string" or text == "" then
		return 0, 0
	end
	if inst.RichText then
		text = stripRichText(text)
	end
	local size = tonumber(inst.TextSize) or 14
	local bold = isBold(inst)
	local lineHeight = size * (tonumber(inst.LineHeight) or 1) * 1.15
	local widest, lines = 0, 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		local w = lineWidth(line, size, bold)
		if maxWidth and inst.TextWrapped and w > maxWidth and maxWidth > 0 then
			-- Greedy word wrap.
			local current = 0
			local count = 1
			local space = 0.28 * size
			for word in line:gmatch("%S+") do
				local ww = lineWidth(word, size, bold)
				if current > 0 and current + space + ww > maxWidth then
					widest = math.max(widest, current)
					count += 1
					current = ww
				else
					current = if current > 0 then current + space + ww else ww
				end
			end
			widest = math.max(widest, current)
			lines += count
		else
			widest = math.max(widest, w)
			lines += 1
		end
	end
	return widest, lines * lineHeight
end

-- ===== Layout =====
local Engine = {}
Engine.__index = Engine

-- Size of `inst` inside a parent content box of pw × ph, at scale k.
function Engine:size(inst, pw: number, ph: number, k: number): (number, number)
	local xs, xo, ys, yo = udim2(inst.Size)
	local constraint = enumName(inst.SizeConstraint, "RelativeXY")
	local refX, refY = pw, ph
	if constraint == "RelativeXX" then
		refY = pw
	elseif constraint == "RelativeYY" then
		refX = ph
	end
	local w = refX * xs + xo * k
	local h = refY * ys + yo * k
	local sizeConstraint = findChildOfClass(inst, "UISizeConstraint")
	if sizeConstraint then
		local minX, minY = vec2(sizeConstraint.MinSize, 0, 0)
		local maxX, maxY = vec2(sizeConstraint.MaxSize, math.huge, math.huge)
		w = math.clamp(w, minX * k, math.max(minX * k, maxX * k))
		h = math.clamp(h, minY * k, math.max(minY * k, maxY * k))
	end
	local auto = enumName(inst.AutomaticSize, "None")
	if auto ~= "None" then
		local needW, needH = self:contentSize(inst, w, h, k, auto)
		if auto == "X" or auto == "XY" then
			w = math.max(w, needW)
		end
		if auto == "Y" or auto == "XY" then
			h = math.max(h, needH)
		end
	end
	local s = ownScale(inst)
	return w * s, h * s
end

local function padding(inst, w: number, h: number, k: number)
	local pad = findChildOfClass(inst, "UIPadding")
	if not pad then
		return 0, 0, 0, 0
	end
	local ts, to = udim(pad.PaddingTop)
	local bs, bo = udim(pad.PaddingBottom)
	local ls, lo = udim(pad.PaddingLeft)
	local rs, ro = udim(pad.PaddingRight)
	return ts * h + to * k, bs * h + bo * k, ls * w + lo * k, rs * w + ro * k
end

-- How big `inst` needs to be for its text and children (AutomaticSize).
function Engine:contentSize(inst, w: number, h: number, k: number, auto: string): (number, number)
	local pt, pb, pl, pr = padding(inst, w, h, k)
	local cw, ch = math.max(0, w - pl - pr), math.max(0, h - pt - pb)
	local needW, needH = 0, 0
	if TEXT[inst.ClassName] and not inst.TextScaled then
		local wrapAt = if auto == "Y" then cw else nil
		needW, needH = GuiLayout.textBounds(inst, wrapAt)
	end
	-- Children are measured against the size before it grows (Size is the minimum).
	for _, p in ipairs(self:arrange(inst, 0, 0, cw, ch, k)) do
		needW = math.max(needW, p.X + p.W, p.W)
		needH = math.max(needH, p.Y + p.H, p.H)
	end
	return needW + pl + pr, needH + pt + pb
end

-- Positions the visible children of `inst` inside a content box at (x, y)
-- of cw × ch. Returns { Inst, X, Y, W, H } for each.
function Engine:arrange(inst, x: number, y: number, cw: number, ch: number, k: number)
	local items = visibleChildren(inst)
	local placed = {}
	local list = findChildOfClass(inst, "UIListLayout")
	local grid = findChildOfClass(inst, "UIGridLayout")
	if grid then
		sortByLayoutOrder(items, grid)
		local cxs, cxo, cys, cyo = udim2(grid.CellSize)
		local cellW, cellH = cw * cxs + cxo * k, ch * cys + cyo * k
		local pxs, pxo, pys, pyo = udim2(grid.CellPadding or { X = { Scale = 0, Offset = 5 }, Y = { Scale = 0, Offset = 5 } })
		local padX, padY = cw * pxs + pxo * k, ch * pys + pyo * k
		local horizontal = enumName(grid.FillDirection, "Horizontal") == "Horizontal"
		local maxCells = tonumber(grid.FillDirectionMaxCells) or 0
		local perLine
		if horizontal then
			perLine = math.max(1, math.floor((cw + padX + 0.01) / math.max(1, cellW + padX)))
		else
			perLine = math.max(1, math.floor((ch + padY + 0.01) / math.max(1, cellH + padY)))
		end
		if maxCells > 0 then
			perLine = math.min(perLine, maxCells)
		end
		local n = #items
		local cols = if horizontal then math.min(perLine, n) else math.ceil(n / perLine)
		local rows = if horizontal then math.ceil(n / perLine) else math.min(perLine, n)
		local blockW = cols * cellW + math.max(0, cols - 1) * padX
		local blockH = rows * cellH + math.max(0, rows - 1) * padY
		local h = enumName(grid.HorizontalAlignment, "Left")
		local v = enumName(grid.VerticalAlignment, "Top")
		local ox = if h == "Center" then (cw - blockW) / 2 elseif h == "Right" then cw - blockW else 0
		local oy = if v == "Center" then (ch - blockH) / 2 elseif v == "Bottom" then ch - blockH else 0
		for i, item in ipairs(items) do
			local col, row
			if horizontal then
				col, row = (i - 1) % perLine, math.floor((i - 1) / perLine)
			else
				row, col = (i - 1) % perLine, math.floor((i - 1) / perLine)
			end
			table.insert(placed, { Inst = item.Inst, Index = item.Index, X = x + ox + col * (cellW + padX), Y = y + oy + row * (cellH + padY), W = cellW, H = cellH })
		end
		return placed
	end
	if list then
		sortByLayoutOrder(items, list)
		local vertical = enumName(list.FillDirection, "Vertical") == "Vertical"
		local ps, po = udim(list.Padding)
		local gap = (if vertical then ch else cw) * ps + po * k
		local hAlign = enumName(list.HorizontalAlignment, "Left")
		local vAlign = enumName(list.VerticalAlignment, "Top")
		local wraps = list.Wraps == true
		-- Split into lines (one line unless Wraps).
		local lines = { { Items = {}, Main = 0, Cross = 0 } }
		local limit = if vertical then ch else cw
		for _, item in ipairs(items) do
			local w, h = self:size(item.Inst, cw, ch, k)
			local main, cross = if vertical then h else w, if vertical then w else h
			local line = lines[#lines]
			if wraps and #line.Items > 0 and line.Main + gap + main > limit + 0.5 then
				line = { Items = {}, Main = 0, Cross = 0 }
				table.insert(lines, line)
			end
			line.Main += (if #line.Items > 0 then gap else 0) + main
			line.Cross = math.max(line.Cross, cross)
			table.insert(line.Items, { Inst = item.Inst, Index = item.Index, W = w, H = h })
		end
		local crossCursor = 0
		local totalCross = 0
		for i, line in ipairs(lines) do
			totalCross += line.Cross + (if i > 1 then gap else 0)
		end
		for _, line in ipairs(lines) do
			local mainStart
			if vertical then
				mainStart = if vAlign == "Center" then (ch - line.Main) / 2 elseif vAlign == "Bottom" then ch - line.Main else 0
			else
				mainStart = if hAlign == "Center" then (cw - line.Main) / 2 elseif hAlign == "Right" then cw - line.Main else 0
			end
			local cursor = mainStart
			for _, it in ipairs(line.Items) do
				local px, py
				if vertical then
					local room = if wraps then line.Cross else cw
					local base = if wraps then crossCursor else 0
					px = base + (if hAlign == "Center" then (room - it.W) / 2 elseif hAlign == "Right" then room - it.W else 0)
					py = cursor
					cursor += it.H + gap
				else
					local room = if wraps then line.Cross else ch
					local base = if wraps then crossCursor else 0
					py = base + (if vAlign == "Center" then (room - it.H) / 2 elseif vAlign == "Bottom" then room - it.H else 0)
					px = cursor
					cursor += it.W + gap
				end
				table.insert(placed, { Inst = it.Inst, Index = it.Index, X = x + px, Y = y + py, W = it.W, H = it.H })
			end
			crossCursor += line.Cross + gap
		end
		-- What Roblox reports as the layout's AbsoluteContentSize.
		local mainTotal, crossTotal = 0, totalCross
		for _, line in ipairs(lines) do
			mainTotal = math.max(mainTotal, line.Main)
		end
		self.content[list] = if vertical then { W = crossTotal, H = mainTotal } else { W = mainTotal, H = crossTotal }
		return placed
	end
	for _, item in ipairs(items) do
		local child = item.Inst
		local w, h = self:size(child, cw, ch, k)
		local xs, xo, ys, yo = udim2(child.Position or { X = { Scale = 0, Offset = 0 }, Y = { Scale = 0, Offset = 0 } })
		local ax, ay = vec2(child.AnchorPoint, 0, 0)
		-- w and h already include the child's own UIScale, which scales around
		-- the anchor point.
		local px = cw * xs + xo * k - ax * w
		local py = ch * ys + yo * k - ay * h
		table.insert(placed, { Inst = child, Index = item.Index, X = x + px, Y = y + py, W = w, H = h })
	end
	return placed
end

local function intersect(a1, b1, a2, b2, c1, d1, c2, d2)
	return math.max(a1, c1), math.max(b1, d1), math.min(a2, c2), math.min(b2, d2)
end

-- Records `inst` at (x, y, w, h) and lays out its subtree.
-- clip: what's actually visible; sclip: what could be, after scrolling the
-- nearest ScrollingFrame (its whole canvas instead of its window).
function Engine:place(inst, x, y, w, h, k, clip, scroll, sclip)
	self.order += 1
	local vx1, vy1, vx2, vy2 = intersect(x, y, x + w, y + h, clip[1], clip[2], clip[3], clip[4])
	local sx1, sy1, sx2, sy2 = intersect(x, y, x + w, y + h, sclip[1], sclip[2], sclip[3], sclip[4])
	self.rects[inst] = { X = x, Y = y, W = w, H = h, VX1 = vx1, VY1 = vy1, VX2 = vx2, VY2 = vy2, SX1 = sx1, SY1 = sy1, SX2 = sx2, SY2 = sy2, Order = self.order, Scroll = scroll, K = k }
	local s = ownScale(inst)
	local kk = k * s
	local childClip, childSClip = clip, sclip
	local clips = inst.ClassName == "ScrollingFrame" or inst.ClassName == "CanvasGroup" or inst.ClipsDescendants == true
	if clips then
		childClip = { vx1, vy1, vx2, vy2 }
		childSClip = { sx1, sy1, sx2, sy2 }
	end
	local pt, pb, pl, pr = padding(inst, w, h, kk)
	local cx, cy, cw, ch = x + pl, y + pt, math.max(0, w - pl - pr), math.max(0, h - pt - pb)
	local childScroll = scroll
	if inst.ClassName == "ScrollingFrame" then
		childScroll = inst
		-- The canvas is at least the window; AutomaticCanvasSize grows it to the content.
		local xs, xo, ys, yo = udim2(inst.CanvasSize or { X = { Scale = 0, Offset = 0 }, Y = { Scale = 0, Offset = 0 } })
		local canvasW = math.max(w, w * xs + xo * kk)
		local canvasH = math.max(h, h * ys + yo * kk)
		local auto = enumName(inst.AutomaticCanvasSize, "None")
		if auto ~= "None" then
			local needW, needH = self:contentSize(inst, canvasW, canvasH, kk, auto)
			if auto == "X" or auto == "XY" then
				canvasW = math.max(canvasW, needW)
			end
			if auto == "Y" or auto == "XY" then
				canvasH = math.max(canvasH, needH)
			end
		end
		local cpx, cpy = vec2(inst.CanvasPosition, 0, 0)
		pt, pb, pl, pr = padding(inst, canvasW, canvasH, kk)
		cx, cy = x - cpx + pl, y - cpy + pt
		cw, ch = math.max(0, canvasW - pl - pr), math.max(0, canvasH - pt - pb)
		self.rects[inst].CanvasW, self.rects[inst].CanvasH = canvasW, canvasH
		-- Scrolling can bring any part of the canvas into the window, along the
		-- directions it scrolls.
		local direction = enumName(inst.ScrollingDirection, "XY")
		local ox, oy = x - cpx, y - cpy
		local shown = sx2 > sx1 and sy2 > sy1
		childSClip = {
			if direction == "Y" then sx1 else ox,
			if direction == "X" then sy1 else oy,
			if direction == "Y" then sx2 elseif shown then ox + canvasW else ox,
			if direction == "X" then sy2 elseif shown then oy + canvasH else oy,
		}
	end
	-- Siblings are drawn in ZIndex order (then child order), whatever the layout order.
	local placed = self:arrange(inst, cx, cy, cw, ch, kk)
	table.sort(placed, function(a, b)
		local za, zb = tonumber(a.Inst.ZIndex) or 1, tonumber(b.Inst.ZIndex) or 1
		if za ~= zb then
			return za < zb
		end
		return a.Index < b.Index
	end)
	for _, p in ipairs(placed) do
		self:place(p.Inst, p.X, p.Y, p.W, p.H, kk, childClip, childScroll, childSClip)
	end
end

local function screenGuis(playerGui)
	local guis = {}
	for i, child in ipairs(childrenOf(playerGui)) do
		if child.ClassName == "ScreenGui" and child.Enabled ~= false then
			table.insert(guis, { Inst = child, Index = i })
		end
	end
	table.sort(guis, function(a, b)
		local da, db = tonumber(a.Inst.DisplayOrder) or 0, tonumber(b.Inst.DisplayOrder) or 0
		if da ~= db then
			return da < db
		end
		return a.Index < b.Index
	end)
	return guis
end

--[[
	screen: { X, Y, W, H } of the whole device screen. Each ScreenGui covers
	its AbsolutePosition/AbsoluteSize (the harness shrinks those for Roblox's
	top bar and the notch when it's given SafeInsets).
]]
function GuiLayout.compute(playerGui, screen)
	local self = setmetatable({ rects = {}, content = {}, order = 0, screen = screen }, Engine)
	for _, entry in ipairs(screenGuis(playerGui)) do
		local gui = entry.Inst
		local x, y = vec2(gui.AbsolutePosition, screen.X, screen.Y)
		local w, h = vec2(gui.AbsoluteSize, screen.W, screen.H)
		self.rects[gui] = { X = x, Y = y, W = w, H = h, VX1 = x, VY1 = y, VX2 = x + w, VY2 = y + h, Order = self.order, K = 1 }
		local clip = { screen.X, screen.Y, screen.X + screen.W, screen.Y + screen.H }
		local items = visibleChildren(gui)
		table.sort(items, function(a, b)
			local za, zb = tonumber(a.Inst.ZIndex) or 1, tonumber(b.Inst.ZIndex) or 1
			if za ~= zb then
				return za < zb
			end
			return a.Index < b.Index
		end)
		for _, item in ipairs(items) do
			local child = item.Inst
			local cw, ch = self:size(child, w, h, 1)
			local xs, xo, ys, yo = udim2(child.Position or { X = { Scale = 0, Offset = 0 }, Y = { Scale = 0, Offset = 0 } })
			local ax, ay = vec2(child.AnchorPoint, 0, 0)
			self:place(child, x + w * xs + xo - ax * cw, y + h * ys + yo - ay * ch, cw, ch, 1, clip, nil, clip)
		end
	end
	return self
end

--[[
	Writes the computed sizes back the way Roblox does after a layout pass:
	AbsoluteSize / AbsolutePosition on GUI objects and AbsoluteContentSize
	on list layouts. Only changed values are written, so the game's
	GetPropertyChangedSignal handlers fire just as they would in Roblox.
	`vector2` makes a Vector2 (the harness's Datatypes.Vector2.new).
]]
function GuiLayout.publish(L, vector2)
	local function set(inst, key, x, y)
		local old = inst[key]
		x, y = math.floor(x + 0.5), math.floor(y + 0.5)
		if type(old) ~= "table" or old.X ~= x or old.Y ~= y then
			inst[key] = vector2(x, y)
		end
	end
	for inst, r in pairs(L.rects) do
		if isGuiObject(inst) then
			set(inst, "AbsolutePosition", r.X, r.Y)
			set(inst, "AbsoluteSize", r.W, r.H)
		end
	end
	for list, size in pairs(L.content) do
		set(list, "AbsoluteContentSize", size.W, size.H)
	end
end

-- Buttons and text boxes that are showing, or would be after scrolling
-- their list (not ones a container cuts off for good).
function GuiLayout.buttons(L)
	local list = {}
	for inst, r in pairs(L.rects) do
		if INTERACTIVE[inst.ClassName] and r.SX2 - r.SX1 > 0.5 and r.SY2 - r.SY1 > 0.5 then
			table.insert(list, inst)
		end
	end
	table.sort(list, function(a, b)
		return L.rects[a].Order < L.rects[b].Order
	end)
	return list
end

-- Would this object take a tap? Buttons and text boxes do; so does any
-- other GUI object with Active = true (scrolling frames by default, and
-- frames a script made Active). Anything else lets the tap through to
-- whatever is underneath, as in Roblox.
local function takesInput(inst)
	if INTERACTIVE[inst.ClassName] then
		return true
	end
	return inst.Active == true
end
GuiLayout.takesInput = takesInput

-- The object that would receive a tap at (x, y): the topmost one that takes input.
function GuiLayout.topmostAt(L, x: number, y: number)
	local best, bestOrder = nil, -math.huge
	for inst, r in pairs(L.rects) do
		if r.Order > bestOrder and x >= r.VX1 and x <= r.VX2 and y >= r.VY1 and y <= r.VY2 and takesInput(inst) then
			best, bestOrder = inst, r.Order
		end
	end
	return best
end

-- Is every ancestor visible, so the object is actually drawn?
function GuiLayout.shown(L, inst): boolean
	return L.rects[inst] ~= nil
end

-- A readable path for reports: "CYL_Main.Root.Menu.Buttons.Play".
function GuiLayout.path(inst): string
	local parts = {}
	local node = inst
	while node and node.ClassName ~= "PlayerGui" do
		table.insert(parts, 1, tostring(node.Name))
		node = node.Parent
	end
	return table.concat(parts, ".")
end

-- Animations that didn't finish: press/pop scales not back at 1, and
-- fades left half-done on something that's showing.
function GuiLayout.stuckAnimations(L)
	local stuck = {}
	for inst in pairs(L.rects) do
		local anim = inst:FindFirstChild("AnimScale")
		-- Pops start from 0.85–0.94; a selected card is held at 1.03 (and the
		-- others at 0.97) on purpose.
		if anim and type(anim.Scale) == "number" and math.abs(anim.Scale - 1) > 0.05 then
			table.insert(stuck, GuiLayout.path(inst) .. " is still scaled to " .. anim.Scale)
		end
		if inst.ClassName == "CanvasGroup" then
			local t = tonumber(inst.GroupTransparency) or 0
			if t > 0.02 and t < 0.98 then
				table.insert(stuck, GuiLayout.path(inst) .. (" is half faded (%.2f)"):format(t))
			end
		end
	end
	table.sort(stuck)
	return stuck
end

return GuiLayout
