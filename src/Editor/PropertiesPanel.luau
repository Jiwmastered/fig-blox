-- PropertiesPanel: the inspector.
--
-- Rebuilds only when the *structure* of the selection changes (different node,
-- or a modifier added/removed). For plain value changes (slider drags, canvas
-- moves, undo) it runs lightweight "updaters" that push current values back into
-- the existing controls, so nothing is destroyed mid-gesture.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Icons = require(FigBlox.UI.Icons)
local ColorPicker = require(FigBlox.UI.ColorPicker)
local SliceEditor = require(FigBlox.UI.SliceEditor)
local Util = require(FigBlox.Core.Util)
local Document = require(FigBlox.Core.Document)

local PropertiesPanel = {}
PropertiesPanel.__index = PropertiesPanel

-- Font is split into a Family dropdown + a Weight dropdown (Figma-style). Each
-- family is resolved to its Family asset string via Font.fromEnum so a family + a
-- weight can be recombined into Font.new(family, weight, style).
local FONT_FAMILY_NAMES = {
	"Gotham", "Arial", "SourceSans", "Roboto", "RobotoMono", "Montserrat", "Nunito",
	"Ubuntu", "Merriweather", "Kalam", "Oswald", "FredokaOne", "Bangers", "Creepster",
	"PatrickHand", "PermanentMarker", "DenkOne", "Michroma", "Jura", "Grenze",
	"IndieFlower", "AmaticSC", "Caveat", "Balthazar", "GrenzeGotisch", "Fondamento",
}
local FONT_FAMILY_OPTIONS = {}
do
	local seen = {}
	for _, name in ipairs(FONT_FAMILY_NAMES) do
		local ok, item = pcall(function()
			return (Enum.Font :: any)[name]
		end)
		if ok and item then
			local ok2, f = pcall(Font.fromEnum, item)
			if ok2 and f and not seen[f.Family] then
				seen[f.Family] = true
				table.insert(FONT_FAMILY_OPTIONS, { text = name, value = f.Family })
			end
		end
	end
end

local WEIGHT_OPTIONS = {
	{ text = "Thin", value = Enum.FontWeight.Thin },
	{ text = "ExtraLight", value = Enum.FontWeight.ExtraLight },
	{ text = "Light", value = Enum.FontWeight.Light },
	{ text = "Regular", value = Enum.FontWeight.Regular },
	{ text = "Medium", value = Enum.FontWeight.Medium },
	{ text = "SemiBold", value = Enum.FontWeight.SemiBold },
	{ text = "Bold", value = Enum.FontWeight.Bold },
	{ text = "ExtraBold", value = Enum.FontWeight.ExtraBold },
	{ text = "Heavy", value = Enum.FontWeight.Heavy },
}

local function enumOptions(enum, names)
	local out = {}
	for _, n in ipairs(names) do
		table.insert(out, { text = n, value = (enum :: any)[n] })
	end
	return out
end

function PropertiesPanel.new(container: Instance, store)
	local self = setmetatable({ store = store, updaters = {} }, PropertiesPanel)
	local pal = Theme.palette()

	local header = Create("Frame", {
		BackgroundColor3 = pal.headerBg,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, Theme.metrics.headerH),
		Parent = container,
		Children = { Widgets.padding({ left = 10 }) },
	})
	self.title = Create("TextLabel", {
		Text = "PROPERTIES",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 12,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.fromScale(1, 1),
		Parent = header,
	})

	self.scroller = Widgets.scroller({
		parent = container,
		size = UDim2.new(1, 0, 1, -Theme.metrics.headerH),
	})
	self.scroller.Position = UDim2.fromOffset(0, Theme.metrics.headerH)
	Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 1),
		Parent = self.scroller,
	})
	-- Breathing room so the last section isn't flush against the window bottom.
	Create("UIPadding", { PaddingBottom = UDim.new(0, 32), Parent = self.scroller })

	self._sig = nil
	self:rebuild()

	self._sub = store:subscribe(function(tag)
		if tag == "selection" then
			self:rebuild()
		elseif tag == "document" then
			local sig = self:_signature()
			if sig ~= self._sig then
				self:rebuild()
			else
				self:_runUpdaters()
			end
		elseif tag == "measured" then
			self:_runUpdaters() -- refresh size fields for Hug/AutomaticSize nodes
		end
	end)

	return self
end

function PropertiesPanel:_signature(): string
	local store = self.store
	local sel = store.selection
	if #sel == 0 then
		return "none"
	elseif #sel > 1 then
		return "multi:" .. #sel
	end
	local node = store:primary()
	if not node then
		return "none"
	end
	local parts = { node.id, node.className }
	-- ScaleType gates which image sub-fields exist (Slice/Tile), so a change to it
	-- must rebuild, not just refresh.
	if node.className == "ImageLabel" or node.className == "ImageButton" then
		local st = node.props.ScaleType
		table.insert(parts, (typeof(st) == "EnumItem") and st.Name or "Stretch")
	end
	for _, c in ipairs(node.children) do
		if Document.isModifier(c) then
			table.insert(parts, c.className)
		end
	end
	return table.concat(parts, "|")
end

function PropertiesPanel:_runUpdaters()
	for _, fn in ipairs(self.updaters) do
		pcall(fn)
	end
end

-- Scrub options for numeric inputs, wired to the store's gesture guard so a
-- whole drag collapses into one undo step even though each tick goes through a
-- recording commit path.
function PropertiesPanel:_scrub(opts)
	local store = self.store
	opts = opts or {}
	return {
		step = opts.step,
		min = opts.min,
		max = opts.max,
		onBegin = function()
			store:beginGesture()
		end,
		onEnd = function()
			store:endGesture()
		end,
	}
end

-- Design-pixel geometry — delegates to Document so the inspector and the constraint
-- math agree. Renderer-independent (ignores zoom); approximate under AutomaticSize.
function PropertiesPanel:_designSize(nodeId: string): Vector2
	return Document.designSize(self.store.document, nodeId)
end

function PropertiesPanel:_parentDesignSize(nodeId: string): Vector2
	return Document.parentDesignSize(self.store.document, nodeId)
end

-- A compact field with an inline left glyph/letter (Figma's "X 0" / "Y 0" style).
-- `prefix` is a one-letter string or an icon function. get():number, commit(text).
function PropertiesPanel:_axisField(parent, prefix, get, commit, opts)
	opts = opts or {}
	local pal = Theme.palette()
	local frame = Create("Frame", {
		BackgroundColor3 = pal.inputBg,
		Size = opts.width or UDim2.new(0.5, -2, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Parent = parent,
		Children = { Widgets.corner(4), Widgets.stroke(pal.inputBorder, 1) },
	})
	local textLeft
	if type(prefix) == "function" then
		local ic = prefix(pal.dimText)
		ic.Size = UDim2.fromOffset(12, 12)
		ic.AnchorPoint = Vector2.new(0, 0.5)
		ic.Position = UDim2.new(0, 6, 0.5, 0)
		ic.Parent = frame
		textLeft = 22
	else
		Create("TextLabel", {
			Text = prefix,
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 12,
			TextColor3 = pal.dimText,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(7, 0),
			Size = UDim2.new(0, 12, 1, 0),
			Parent = frame,
		})
		textLeft = 21
	end
	local rightPad = opts.suffix and 16 or 4
	local box = Create("TextBox", {
		Text = Util.fmt(get()),
		ClearTextOnFocus = false,
		FontFace = Theme.font.regular,
		TextSize = 13,
		TextColor3 = pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(textLeft, 0),
		Size = UDim2.new(1, -(textLeft + rightPad), 1, 0),
		Parent = frame,
	})
	if opts.suffix then
		Create("TextLabel", {
			Text = opts.suffix,
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 12,
			TextColor3 = pal.dimText,
			TextXAlignment = Enum.TextXAlignment.Right,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -4, 0, 0),
			Size = UDim2.new(0, 12, 1, 0),
			Parent = frame,
		})
	end
	box.FocusLost:Connect(function()
		commit(box.Text)
	end)
	-- Figma: drag on the field's prefix glyph to scrub the number.
	local hotspot = Create("TextButton", {
		Name = "ScrubStrip",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.new(0, textLeft, 1, 0),
		ZIndex = frame.ZIndex + 1,
		Parent = frame,
	})
	Widgets.bindScrub(hotspot, {
		value = get,
		apply = function(v)
			commit(Util.fmt(v)) -- the emitted update refreshes the box text
		end,
		onBegin = function()
			self.store:beginGesture()
		end,
		onEnd = function()
			self.store:endGesture()
		end,
		step = opts.scrubStep,
		min = opts.scrubMin,
		max = opts.scrubMax,
	})
	table.insert(self.updaters, function()
		if not box:IsFocused() then
			box.Text = Util.fmt(get())
		end
	end)
	return frame, box
end

-- The current Figma constraint mode per axis. The mode chosen in the UI is
-- stored on the node (moves/resizes rewrite offsets, which would make it
-- underivable); the AnchorPoint/scale heuristic is only a fallback for nodes
-- that never had a constraint set explicitly.
function PropertiesPanel:_constraintModes(pid: string): (string, string)
	local n = self.store:getNode(pid)
	local anc = (n and n.props.AnchorPoint) or Vector2.new(0, 0)
	local size = (n and n.props.Size) or UDim2.new()
	local pos = (n and n.props.Position) or UDim2.new()
	local function mode(ancV, sScale, pScale, pOffset, far, near)
		if sScale >= 0.999 then
			return "stretch"
		elseif math.abs(ancV - 1) < 0.02 then
			return far
		elseif math.abs(ancV - 0.5) < 0.02 then
			return "center"
		elseif pScale ~= 0 and math.abs(pOffset) < 0.5 then
			return "scale"
		end
		return near
	end
	local stored = (n and n.constraints) or {}
	return stored.h or mode(anc.X, size.X.Scale, pos.X.Scale, pos.X.Offset, "right", "left"),
		stored.v or mode(anc.Y, size.Y.Scale, pos.Y.Scale, pos.Y.Offset, "bottom", "top")
end

-- Current sizing mode of one axis: fixed / hug / fill (mirrors Store:setDimensionSizing).
function PropertiesPanel:_dimensionMode(pid: string, axis: string): string
	local n = self.store:getNode(pid)
	if not n then
		return "fixed"
	end
	local auto = n.props.AutomaticSize or Enum.AutomaticSize.None
	local hug = (axis == "x" and (auto == Enum.AutomaticSize.X or auto == Enum.AutomaticSize.XY))
		or (axis == "y" and (auto == Enum.AutomaticSize.Y or auto == Enum.AutomaticSize.XY))
	if hug then
		return "hug"
	end
	local parent = self.store:getParent(pid)
	local listLayout = parent and self.store:getModifier(parent.id, "UIListLayout")
	local primaryAxis = listLayout and ((listLayout.props.FillDirection == Enum.FillDirection.Horizontal) and "x" or "y") or nil
	if primaryAxis == axis and self.store:getModifier(pid, "UIFlexItem") then
		return "fill"
	end
	local size = n.props.Size or UDim2.new()
	local scale = (axis == "x") and size.X.Scale or size.Y.Scale
	if scale >= 0.999 then
		return "fill"
	end
	return "fixed"
end

-- Current Figma text resizing mode from AutomaticSize.
function PropertiesPanel:_textSizingMode(pid: string): string
	local n = self.store:getNode(pid)
	local auto = (n and n.props.AutomaticSize) or Enum.AutomaticSize.None
	if auto == Enum.AutomaticSize.XY then
		return "auto_width"
	elseif auto == Enum.AutomaticSize.Y then
		return "auto_height"
	end
	return "fixed"
end

-- One dimension row: a Fixed/Hug/Fill dropdown + the px field (design size on that axis).
function PropertiesPanel:_dimRow(parent, pid, label, axis)
	local store = self.store
	local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
	local function getPx()
		-- Effective size: the measured (rendered) size on Hug axes, stored size otherwise.
		local ds = store:effectiveSize(pid)
		return axis == "x" and ds.X or ds.Y
	end
	local box, ctrl = Widgets.textInput({
		text = Util.fmt(getPx()), align = Enum.TextXAlignment.Center, size = UDim2.new(0.42, -2, 1, 0),
		scrub = self:_scrub({ min = 0 }),
		onCommit = function(t)
			local n = store:getNode(pid)
			if not n then
				return
			end
			local size = n.props.Size or UDim2.new()
			local v = Util.toNumber(t, getPx())
			store:setPropCommit(pid, "Size", axis == "x"
				and UDim2.new(0, Util.round(v), size.Y.Scale, size.Y.Offset)
				or UDim2.new(size.X.Scale, size.X.Offset, 0, Util.round(v)))
		end,
	})
	box.Parent = control
	-- Only offer Hug/Fill where they're valid: Hug needs text or children, Fill needs
	-- an auto-layout parent (mirrors Store:canHug / canFill, which also enforce it).
	local dimOptions = { { value = "fixed", text = "Fixed" } }
	if store:canHug(pid) then
		table.insert(dimOptions, { value = "hug", text = "Hug" })
	end
	if store:canFill(pid) then
		table.insert(dimOptions, { value = "fill", text = "Fill" })
	end
	local _, setDD = Widgets.dropdown({
		options = dimOptions,
		value = self:_dimensionMode(pid, axis),
		parent = control,
		size = UDim2.new(0.58, -2, 1, 0),
		onChange = function(m)
			store:setDimensionSizing(pid, axis, m)
		end,
	})
	table.insert(self.updaters, function()
		setDD(self:_dimensionMode(pid, axis))
		if not box:IsFocused() then
			ctrl.set(Util.fmt(getPx()))
		end
	end)
end

-- Padding: a simple X (left/right) + Y (top/bottom) row, with a "…" toggle that
-- reveals the per-side 2×2 grid. The UIPadding modifier is auto-added/removed.
function PropertiesPanel:_paddingControls(parent, pid)
	local store = self.store
	local fieldH = Theme.metrics.fieldH
	local function getOff(side)
		local m = store:getModifier(pid, "UIPadding")
		local v = m and m.props[side]
		return (typeof(v) == "UDim" and v.Offset) or 0
	end

	local _, simpleCtrl = Widgets.row("Padding", { parent = parent, labelWidth = 64 })
	local advBox
	self:_axisField(simpleCtrl, "X", function() return getOff("PaddingLeft") end, function(t)
		local v = Util.toNumber(t, getOff("PaddingLeft"))
		store:setPadding(pid, { PaddingLeft = v, PaddingRight = v })
	end, { width = UDim2.new(0.5, -16, 0, fieldH) })
	self:_axisField(simpleCtrl, "Y", function() return getOff("PaddingTop") end, function(t)
		local v = Util.toNumber(t, getOff("PaddingTop"))
		store:setPadding(pid, { PaddingTop = v, PaddingBottom = v })
	end, { width = UDim2.new(0.5, -16, 0, fieldH) })
	Widgets.iconButton({ icon = Icons.padding, parent = simpleCtrl, size = fieldH, onClick = function()
		if advBox then
			advBox.Visible = not advBox.Visible
		end
	end })

	advBox = Create("Frame", {
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
		Visible = false,
		Parent = parent,
		Children = { Widgets.vlist(4) },
	})
	local function advRow(a, la, b, lb)
		local r = Create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, fieldH), Parent = advBox, Children = { Widgets.hlist(4) } })
		self:_axisField(r, la, function() return getOff(a) end, function(t)
			store:setPadding(pid, { [a] = Util.toNumber(t, getOff(a)) })
		end, { width = UDim2.new(0.5, -2, 0, fieldH) })
		self:_axisField(r, lb, function() return getOff(b) end, function(t)
			store:setPadding(pid, { [b] = Util.toNumber(t, getOff(b)) })
		end, { width = UDim2.new(0.5, -2, 0, fieldH) })
	end
	advRow("PaddingTop", "T", "PaddingBottom", "B")
	advRow("PaddingLeft", "L", "PaddingRight", "R")
end

-- Field builders (closures capture store + the primary id) -----------------

function PropertiesPanel:_makeBuilders(pid: string)
	local store = self.store
	local updaters = self.updaters

	local function getNode()
		return store:getNode(pid)
	end
	local function getProp(name, default, targetId)
		local n = store:getNode(targetId or pid)
		if n and n.props[name] ~= nil then
			return n.props[name]
		end
		return default
	end

	local B = {}

	function B.numField(parent, label, propName, opts)
		opts = opts or {}
		local targetId = opts.targetId or pid
		local row, control = Widgets.row(label, { parent = parent, labelWidth = opts.labelWidth or 64 })
		local box, ctrl = Widgets.textInput({
			text = Util.fmt(getProp(propName, 0, targetId)),
			align = Enum.TextXAlignment.Center,
			size = UDim2.new(1, 0, 1, 0),
			scrub = self:_scrub({ step = opts.step, min = opts.min, max = opts.max }),
			onCommit = function(text)
				store:setPropCommit(targetId, propName, Util.toNumber(text, getProp(propName, 0, targetId)))
			end,
		})
		box.Parent = control
		table.insert(updaters, function()
			if not box:IsFocused() then
				ctrl.set(Util.fmt(getProp(propName, 0, targetId)))
			end
		end)
		return row
	end

	function B.udim2Field(parent, label, propName)
		local function get()
			return getProp(propName, UDim2.new()) :: UDim2
		end
		local function build(axis: string, isX: boolean, order: number)
			local _, control = Widgets.row(label .. " " .. axis, { parent = parent, labelWidth = 64, layoutOrder = order })
			local sBox, sCtrl = Widgets.textInput({
				text = Util.fmt(isX and get().X.Scale or get().Y.Scale),
				align = Enum.TextXAlignment.Center,
				placeholder = "scale",
				size = UDim2.new(0.5, -2, 1, 0),
				scrub = self:_scrub({ step = 0.01 }),
				onCommit = function(text)
					local ud = get()
					local n = Util.toNumber(text, isX and ud.X.Scale or ud.Y.Scale)
					local nd = isX and UDim2.new(n, ud.X.Offset, ud.Y.Scale, ud.Y.Offset)
						or UDim2.new(ud.X.Scale, ud.X.Offset, n, ud.Y.Offset)
					store:setPropCommit(pid, propName, nd)
				end,
			})
			local oBox, oCtrl = Widgets.textInput({
				text = Util.fmt(isX and get().X.Offset or get().Y.Offset),
				align = Enum.TextXAlignment.Center,
				placeholder = "px",
				size = UDim2.new(0.5, -2, 1, 0),
				scrub = self:_scrub(),
				onCommit = function(text)
					local ud = get()
					local n = Util.toNumber(text, isX and ud.X.Offset or ud.Y.Offset)
					local nd = isX and UDim2.new(ud.X.Scale, n, ud.Y.Scale, ud.Y.Offset)
						or UDim2.new(ud.X.Scale, ud.X.Offset, ud.Y.Scale, n)
					store:setPropCommit(pid, propName, nd)
				end,
			})
			sBox.Parent = control
			oBox.Parent = control
			table.insert(updaters, function()
				local ud = get()
				if not sBox:IsFocused() then
					sCtrl.set(Util.fmt(isX and ud.X.Scale or ud.Y.Scale))
				end
				if not oBox:IsFocused() then
					oCtrl.set(Util.fmt(isX and ud.X.Offset or ud.Y.Offset))
				end
			end)
		end
		build("X", true, 1)
		build("Y", false, 2)
	end

	-- Two px fields (X / Y) showing the node's true DESIGN pixels (scale*parent +
	-- offset), the Figma-style "show pixels, keep scale under the hood" model. Editing
	-- adjusts only the Offset so the on-canvas px matches the typed value while any
	-- Scale (set via Constraints / Advanced for responsiveness) is preserved.
	function B.offsetField(parent, label, propName, opts)
		opts = opts or {}
		local labels = opts.axisLabels or { "X", "Y" }
		local function get()
			return getProp(propName, UDim2.new()) :: UDim2
		end
		local function parentDesign()
			return self:_parentDesignSize(pid)
		end
		local function pxOf(isX: boolean): number
			local ud, pd = get(), parentDesign()
			if isX then
				return pd.X * ud.X.Scale + ud.X.Offset
			end
			return pd.Y * ud.Y.Scale + ud.Y.Offset
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = opts.labelWidth or 64 })
		local function axis(isX: boolean)
			local box, ctrl = Widgets.textInput({
				text = Util.fmt(pxOf(isX)),
				align = Enum.TextXAlignment.Center,
				placeholder = isX and labels[1] or labels[2],
				size = UDim2.new(0.5, -2, 1, 0),
				scrub = self:_scrub(),
				onCommit = function(text)
					local ud, pd = get(), parentDesign()
					local v = Util.toNumber(text, pxOf(isX))
					local nd
					if isX then
						nd = UDim2.new(ud.X.Scale, Util.round(v - pd.X * ud.X.Scale), ud.Y.Scale, ud.Y.Offset)
					else
						nd = UDim2.new(ud.X.Scale, ud.X.Offset, ud.Y.Scale, Util.round(v - pd.Y * ud.Y.Scale))
					end
					store:setPropCommit(pid, propName, nd)
				end,
			})
			box.Parent = control
			table.insert(updaters, function()
				if not box:IsFocused() then
					ctrl.set(Util.fmt(pxOf(isX)))
				end
			end)
		end
		axis(true)
		axis(false)
	end

	-- Opacity slider shown as 0..100% but stored as the matching Transparency
	-- (0% opacity == fully transparent). targetId lets it drive a modifier's prop.
	function B.opacityField(parent, label, propName, opts)
		opts = opts or {}
		local targetId = opts.targetId or pid
		local function opacity()
			return (1 - getProp(propName, 0, targetId)) * 100
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local numBox, numCtrl
		local slider, setSlider = Widgets.slider({
			min = 0, max = 100, value = opacity(), step = 1,
			size = UDim2.new(1, -46, 1, 0),
			onBegin = function()
				store:record()
			end,
			onChange = function(v)
				store:setProp(targetId, propName, 1 - v / 100)
				if numCtrl then
					numCtrl.set(Util.fmt(v))
				end
			end,
		})
		slider.Parent = control
		numBox, numCtrl = Widgets.textInput({
			text = Util.fmt(opacity()), align = Enum.TextXAlignment.Center, size = UDim2.new(0, 42, 1, 0),
			scrub = self:_scrub({ min = 0, max = 100 }),
			onCommit = function(text)
				local v = Util.clamp(Util.toNumber(text, opacity()), 0, 100)
				store:setPropCommit(targetId, propName, 1 - v / 100)
			end,
		})
		numBox.Parent = control
		table.insert(updaters, function()
			setSlider(opacity())
			if not numBox:IsFocused() then
				numCtrl.set(Util.fmt(opacity()))
			end
		end)
	end

	-- Corner radius (auto-creates/removes the UICorner modifier). The main field is
	-- the px radius; the corner icon toggles the advanced controls: a %-of-size
	-- radius (UDim.Scale — what pills/circles use) and a Pill preset.
	function B.cornerField(parent, label)
		local fieldH = Theme.metrics.fieldH
		local function getCorner(): UDim
			local m = store:getModifier(pid, "UICorner")
			if m and typeof(m.props.CornerRadius) == "UDim" then
				return m.props.CornerRadius
			end
			return UDim.new(0, 0)
		end
		local function setCorner(scale: number, offset: number)
			scale = Util.clamp(scale, 0, 0.5)
			offset = math.max(0, offset)
			if scale <= 0 and offset <= 0 then
				store:removeModifier(pid, "UICorner")
				return
			end
			local mod = store:ensureModifier(pid, "UICorner")
			if mod then
				store:setPropCommit(mod.id, "CornerRadius", UDim.new(Util.round(scale, 3), Util.round(offset)))
			end
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local advBox
		local box, ctrl = Widgets.textInput({
			text = Util.fmt(getCorner().Offset), align = Enum.TextXAlignment.Center,
			size = UDim2.new(1, -(fieldH + 4), 1, 0),
			scrub = self:_scrub({ min = 0 }),
			onCommit = function(text)
				local ud = getCorner()
				setCorner(ud.Scale, Util.toNumber(text, ud.Offset))
			end,
		})
		box.Parent = control
		Widgets.iconButton({ icon = Icons.corner, parent = control, size = fieldH, onClick = function()
			if advBox then
				advBox.Visible = not advBox.Visible
			end
		end })

		advBox = Create("Frame", {
			BackgroundTransparency = 1,
			AutomaticSize = Enum.AutomaticSize.Y,
			Size = UDim2.new(1, 0, 0, 0),
			Visible = false,
			Parent = parent,
			Children = { Widgets.vlist(4) },
		})
		local _, scaleControl = Widgets.row("Radius %", { parent = advBox, labelWidth = 64 })
		local sBox, sCtrl = Widgets.textInput({
			text = Util.fmt(getCorner().Scale * 100), align = Enum.TextXAlignment.Center,
			size = UDim2.new(1, 0, 1, 0),
			scrub = self:_scrub({ min = 0, max = 50 }),
			onCommit = function(text)
				local ud = getCorner()
				setCorner(Util.toNumber(text, ud.Scale * 100) / 100, ud.Offset)
			end,
		})
		sBox.Parent = scaleControl
		local _, presetControl = Widgets.row("Preset", { parent = advBox, labelWidth = 64 })
		Widgets.button({ text = "Pill / circle", parent = presetControl, size = UDim2.new(0.5, -2, 1, 0), onClick = function()
			setCorner(0.5, 0)
		end })
		Widgets.button({ text = "Square", parent = presetControl, size = UDim2.new(0.5, -2, 1, 0), onClick = function()
			setCorner(0, 0)
		end })

		table.insert(updaters, function()
			local ud = getCorner()
			if not box:IsFocused() then
				ctrl.set(Util.fmt(ud.Offset))
			end
			if not sBox:IsFocused() then
				sCtrl.set(Util.fmt(ud.Scale * 100))
			end
		end)
	end

	function B.vector2Field(parent, label, propName)
		local function get()
			return getProp(propName, Vector2.new()) :: Vector2
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local xBox, xCtrl = Widgets.textInput({
			text = Util.fmt(get().X), align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
			onCommit = function(text)
				store:setPropCommit(pid, propName, Vector2.new(Util.toNumber(text, get().X), get().Y))
			end,
		})
		local yBox, yCtrl = Widgets.textInput({
			text = Util.fmt(get().Y), align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
			onCommit = function(text)
				store:setPropCommit(pid, propName, Vector2.new(get().X, Util.toNumber(text, get().Y)))
			end,
		})
		xBox.Parent = control
		yBox.Parent = control
		table.insert(updaters, function()
			if not xBox:IsFocused() then
				xCtrl.set(Util.fmt(get().X))
			end
			if not yBox:IsFocused() then
				yCtrl.set(Util.fmt(get().Y))
			end
		end)
	end

	function B.colorField(parent, label, propName, targetId)
		targetId = targetId or pid
		local function get()
			return getProp(propName, Color3.new(1, 1, 1), targetId) :: Color3
		end
		local row, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local swatch, setSwatch = Widgets.swatch({ color = get(), size = UDim2.new(1, 0, 1, 0) })
		swatch.Parent = control
		swatch.Activated:Connect(function()
			ColorPicker.open(swatch, get(), {
				onBegin = function()
					store:record()
				end,
				onChange = function(c)
					store:setProp(targetId, propName, c)
					setSwatch(c)
				end,
			})
		end)
		table.insert(updaters, function()
			setSwatch(get())
		end)
		return row
	end

	function B.sliderField(parent, label, propName, min, max, opts)
		opts = opts or {}
		local targetId = opts.targetId or pid
		local function get()
			return getProp(propName, min, targetId)
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local numBox, numCtrl
		local slider, setSlider = Widgets.slider({
			min = min, max = max, value = get(), step = opts.step,
			size = UDim2.new(1, -46, 1, 0),
			onBegin = function()
				store:record()
			end,
			onChange = function(v)
				store:setProp(targetId, propName, v)
				if numCtrl then
					numCtrl.set(Util.fmt(v))
				end
			end,
		})
		slider.Parent = control
		numBox, numCtrl = Widgets.textInput({
			text = Util.fmt(get()), align = Enum.TextXAlignment.Center, size = UDim2.new(0, 42, 1, 0),
			scrub = self:_scrub({ step = opts.step, min = min, max = max }),
			onCommit = function(text)
				store:setPropCommit(targetId, propName, Util.clamp(Util.toNumber(text, get()), min, max))
			end,
		})
		numBox.Parent = control
		table.insert(updaters, function()
			setSlider(get())
			if not numBox:IsFocused() then
				numCtrl.set(Util.fmt(get()))
			end
		end)
	end

	function B.checkField(parent, label, getValue, setValue)
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local _, setBox = Widgets.checkbox({
			value = getValue(),
			parent = control,
			onChange = function(v)
				setValue(v)
			end,
		})
		table.insert(updaters, function()
			setBox(getValue())
		end)
	end

	function B.dropdownField(parent, label, options, propName, opts)
		opts = opts or {}
		local targetId = opts.targetId or pid
		local function get()
			return getProp(propName, options[1] and options[1].value, targetId)
		end
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
		local _, setDD = Widgets.dropdown({
			options = options, value = get(), parent = control, size = UDim2.new(1, 0, 1, 0),
			onChange = function(v)
				store:setPropCommit(targetId, propName, v)
			end,
		})
		table.insert(updaters, function()
			setDD(get())
		end)
	end

	function B.textField(parent, label, propName)
		local _, control = Widgets.row(label, { parent = parent, labelWidth = 64, height = 44 })
		local box, ctrl = Widgets.textInput({
			text = getProp(propName, ""),
			align = Enum.TextXAlignment.Left,
			size = UDim2.new(1, 0, 1, 0),
			onCommit = function(text)
				store:setPropCommit(pid, propName, text)
			end,
		})
		box.TextWrapped = true
		box.TextYAlignment = Enum.TextYAlignment.Top
		box.MultiLine = true
		box.Parent = control
		table.insert(updaters, function()
			if not box:IsFocused() then
				ctrl.set(getProp(propName, ""))
			end
		end)
	end

	return B, getNode, getProp
end

-- Modifier on/off toggle helper.
function PropertiesPanel:_modifierToggle(content, pid, className, label, buildBody)
	local store = self.store
	local has = store:getModifier(pid, className) ~= nil
	local _, control = Widgets.row(label, { parent = content, labelWidth = 90 })
	local _, setBox = Widgets.checkbox({
		value = has,
		parent = control,
		onChange = function(v)
			if v then
				store:ensureModifier(pid, className)
			else
				store:removeModifier(pid, className)
			end
		end,
	})
	table.insert(self.updaters, function()
		setBox(store:getModifier(pid, className) ~= nil)
	end)
	if has and buildBody then
		buildBody(store:getModifier(pid, className))
	end
end

-- Rebuild --------------------------------------------------------------

function PropertiesPanel:rebuild()
	self._sig = self:_signature()
	for _, child in ipairs(self.scroller:GetChildren()) do
		if not child:IsA("UILayout") then
			child:Destroy()
		end
	end
	table.clear(self.updaters)

	local store = self.store
	local sel = store.selection

	if #sel == 0 then
		self.title.Text = "DESIGN"
		self:_buildDocumentSection()
		return
	elseif #sel > 1 then
		self.title.Text = string.upper(#sel .. " selected")
		self:_buildMultiSection(#sel)
		return
	end

	local node = store:primary()
	if not node then
		return
	end
	self.title.Text = string.upper(node.name)
	self:_buildSingleSections(node)
end

function PropertiesPanel:_section(title, order, expanded)
	return Widgets.section(title, { parent = self.scroller, layoutOrder = order, expanded = expanded ~= false })
end

function PropertiesPanel:_buildDocumentSection()
	local store = self.store
	local pid = store.document.id
	local B = self:_makeBuilders(pid)

	local canvas = self:_section("Canvas", 1)
	local cs = store:getCanvasSize()
	local _, control = Widgets.row("Size", { parent = canvas.content, labelWidth = 64 })
	local wBox, wCtrl = Widgets.textInput({
		text = Util.fmt(cs.X), align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
		scrub = self:_scrub({ min = 16 }),
		onCommit = function(text)
			local size = store:getCanvasSize()
			store:setCanvasSize(Vector2.new(math.max(16, Util.toNumber(text, size.X)), size.Y))
		end,
	})
	local hBox, hCtrl = Widgets.textInput({
		text = Util.fmt(cs.Y), align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
		scrub = self:_scrub({ min = 16 }),
		onCommit = function(text)
			local size = store:getCanvasSize()
			store:setCanvasSize(Vector2.new(size.X, math.max(16, Util.toNumber(text, size.Y))))
		end,
	})
	wBox.Parent = control
	hBox.Parent = control
	table.insert(self.updaters, function()
		local s = store:getCanvasSize()
		if not wBox:IsFocused() then
			wCtrl.set(Util.fmt(s.X))
		end
		if not hBox:IsFocused() then
			hCtrl.set(Util.fmt(s.Y))
		end
	end)

	B.colorField(canvas.content, "Background", "BackgroundColor3")
	Widgets.button({
		text = "Flatten to pixels",
		parent = canvas.content,
		onClick = function()
			store:bakeToOffset()
		end,
	})

	-- Container: which LayerCollector this exports to, plus its properties.
	local container = self:_section("Container", 2)
	local _, typeControl = Widgets.row("Type", { parent = container.content, labelWidth = 64 })
	local _, setType = Widgets.dropdown({
		options = {
			{ value = "ScreenGui", text = "ScreenGui" },
			{ value = "SurfaceGui", text = "SurfaceGui" },
			{ value = "BillboardGui", text = "BillboardGui" },
		},
		value = store:getGuiType(),
		parent = typeControl,
		size = UDim2.new(1, 0, 1, 0),
		onChange = function(v)
			store:setGuiType(v)
		end,
	})
	table.insert(self.updaters, function()
		setType(store:getGuiType())
	end)
	local function rootCheck(parent, label, propName)
		B.checkField(parent, label, function()
			local n = store:getNode(pid)
			return n and n.props[propName] == true
		end, function(v)
			store:setPropCommit(pid, propName, v)
		end)
	end
	local gt = store:getGuiType()
	if gt == "ScreenGui" then
		B.dropdownField(container.content, "Insets",
			enumOptions(Enum.ScreenInsets, { "None", "DeviceSafeInsets", "CoreUISafeInsets" }), "ScreenInsets")
		rootCheck(container.content, "Ignore inset", "IgnoreGuiInset")
		B.numField(container.content, "Order", "DisplayOrder")
		rootCheck(container.content, "Reset on spawn", "ResetOnSpawn")
		rootCheck(container.content, "Safe area clip", "ClipToDeviceSafeArea")
	elseif gt == "SurfaceGui" then
		B.dropdownField(container.content, "Face",
			enumOptions(Enum.NormalId, { "Front", "Back", "Top", "Bottom", "Left", "Right" }), "Face")
		B.numField(container.content, "Px/stud", "PixelsPerStud")
		rootCheck(container.content, "Always on top", "AlwaysOnTop")
		B.sliderField(container.content, "Light", "LightInfluence", 0, 1, { step = 0.01 })
	elseif gt == "BillboardGui" then
		B.udim2Field(container.content, "Size", "Size")
		B.numField(container.content, "Max dist", "MaxDistance")
		rootCheck(container.content, "Always on top", "AlwaysOnTop")
		B.sliderField(container.content, "Light", "LightInfluence", 0, 1, { step = 0.01 })
	end

	local presets = self:_section("Device presets", 3, false)
	local function presetButton(name, w, h)
		Widgets.button({
			text = name .. "  (" .. w .. "×" .. h .. ")",
			parent = presets.content,
			onClick = function()
				store:setCanvasSize(Vector2.new(w, h))
			end,
		})
	end
	presetButton("Desktop", 1280, 720)
	presetButton("Tablet", 1024, 768)
	presetButton("Phone", 390, 844)
end

function PropertiesPanel:_buildMultiSection(count)
	local store = self.store

	-- Bulk edit: every control here writes to ALL selected objects (one undo
	-- entry per gesture). Values shown are the first selected object's.
	local function selectedNodes()
		local out = {}
		for _, id in ipairs(store.selection) do
			local n = store:getNode(id)
			if n and n ~= store.document then
				table.insert(out, n)
			end
		end
		return out
	end
	local function isText(n)
		return n.className == "TextLabel" or n.className == "TextButton" or n.className == "TextBox"
	end
	local function firstProp(name, default, filter)
		for _, n in ipairs(selectedNodes()) do
			if (not filter or filter(n)) and n.props[name] ~= nil then
				return n.props[name]
			end
		end
		return default
	end
	local anyText = false
	for _, n in ipairs(selectedNodes()) do
		if isText(n) then
			anyText = true
			break
		end
	end

	local edit = self:_section("Edit", 1)
	local function bulkColor(label, propName, filter)
		local _, control = Widgets.row(label, { parent = edit.content, labelWidth = 64 })
		local swatch, setSwatch = Widgets.swatch({
			color = firstProp(propName, Color3.new(1, 1, 1), filter),
			size = UDim2.new(1, 0, 1, 0),
		})
		swatch.Parent = control
		swatch.Activated:Connect(function()
			ColorPicker.open(swatch, firstProp(propName, Color3.new(1, 1, 1), filter), {
				onBegin = function()
					store:record()
				end,
				onChange = function(c)
					store:setPropOnSelectionLive(propName, c, filter)
					setSwatch(c)
				end,
			})
		end)
		table.insert(self.updaters, function()
			setSwatch(firstProp(propName, Color3.new(1, 1, 1), filter))
		end)
	end
	local function bulkOpacity(label, propName)
		local function opacity()
			return (1 - firstProp(propName, 0)) * 100
		end
		local _, control = Widgets.row(label, { parent = edit.content, labelWidth = 64 })
		local numBox, numCtrl
		local slider, setSlider = Widgets.slider({
			min = 0, max = 100, value = opacity(), step = 1,
			size = UDim2.new(1, -46, 1, 0),
			onBegin = function()
				store:record()
			end,
			onChange = function(v)
				store:setPropOnSelectionLive(propName, 1 - v / 100)
				if numCtrl then
					numCtrl.set(Util.fmt(v))
				end
			end,
		})
		slider.Parent = control
		numBox, numCtrl = Widgets.textInput({
			text = Util.fmt(opacity()), align = Enum.TextXAlignment.Center, size = UDim2.new(0, 42, 1, 0),
			scrub = self:_scrub({ min = 0, max = 100 }),
			onCommit = function(text)
				local v = Util.clamp(Util.toNumber(text, opacity()), 0, 100)
				store:setPropOnSelection(propName, 1 - v / 100)
			end,
		})
		numBox.Parent = control
		table.insert(self.updaters, function()
			setSlider(opacity())
			if not numBox:IsFocused() then
				numCtrl.set(Util.fmt(opacity()))
			end
		end)
	end
	local function bulkNumber(label, propName, minV, filter)
		local function get()
			return firstProp(propName, 0, filter)
		end
		local _, control = Widgets.row(label, { parent = edit.content, labelWidth = 64 })
		local box, ctrl = Widgets.textInput({
			text = Util.fmt(get()), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
			scrub = self:_scrub({ min = minV }),
			onCommit = function(text)
				local v = Util.toNumber(text, get())
				if minV then
					v = math.max(minV, v)
				end
				store:setPropOnSelection(propName, v, filter)
			end,
		})
		box.Parent = control
		table.insert(self.updaters, function()
			if not box:IsFocused() then
				ctrl.set(Util.fmt(get()))
			end
		end)
	end

	bulkColor("Fill", "BackgroundColor3")
	bulkOpacity("Opacity", "BackgroundTransparency")
	if anyText then
		bulkColor("Text color", "TextColor3", isText)
		bulkNumber("Text size", "TextSize", 1, isText)
	end

	-- Corner radius across the selection (adds/removes each node's UICorner).
	local function firstCorner()
		for _, n in ipairs(selectedNodes()) do
			local m = store:getModifier(n.id, "UICorner")
			if m and typeof(m.props.CornerRadius) == "UDim" then
				return m.props.CornerRadius.Offset
			end
		end
		return 0
	end
	local _, cornerControl = Widgets.row("Corner", { parent = edit.content, labelWidth = 64 })
	local cornerBox, cornerCtrl = Widgets.textInput({
		text = Util.fmt(firstCorner()), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
		scrub = self:_scrub({ min = 0 }),
		onCommit = function(text)
			local v = math.max(0, Util.round(Util.toNumber(text, firstCorner())))
			store:beginGesture() -- one undo entry across all the modifier edits
			for _, n in ipairs(selectedNodes()) do
				if v > 0 then
					local mod = store:ensureModifier(n.id, "UICorner")
					if mod then
						store:setProp(mod.id, "CornerRadius", UDim.new(0, v))
					end
				else
					store:removeModifier(n.id, "UICorner")
				end
			end
			store:endGesture()
		end,
	})
	cornerBox.Parent = cornerControl
	table.insert(self.updaters, function()
		if not cornerBox:IsFocused() then
			cornerCtrl.set(Util.fmt(firstCorner()))
		end
	end)

	local actions = self:_section("Selection", 2)

	-- Align + distribute over the whole selection (Figma align bar).
	local _, alignControl = Widgets.row("Align", { parent = actions.content, labelWidth = 64 })
	local function alignBtn(icon, mode)
		Widgets.iconButton({
			icon = icon,
			parent = alignControl,
			size = Theme.metrics.fieldH,
			onClick = function()
				store:alignSelection(mode)
			end,
		})
	end
	alignBtn(Icons.alignLeft, "left")
	alignBtn(Icons.alignHCenter, "hcenter")
	alignBtn(Icons.alignRight, "right")
	alignBtn(Icons.alignTop, "top")
	alignBtn(Icons.alignVCenter, "vcenter")
	alignBtn(Icons.alignBottom, "bottom")

	local _, distControl = Widgets.row("Distribute", { parent = actions.content, labelWidth = 64 })
	Widgets.iconButton({ icon = Icons.alignHCenter, parent = distControl, size = Theme.metrics.fieldH, onClick = function()
		store:distributeSelection("x")
	end })
	Widgets.iconButton({ icon = Icons.alignVCenter, parent = distControl, size = Theme.metrics.fieldH, onClick = function()
		store:distributeSelection("y")
	end })

	Widgets.button({
		text = "Group selection",
		parent = actions.content,
		onClick = function()
			store:groupSelection()
		end,
	})
	Widgets.button({
		text = "Ungroup",
		parent = actions.content,
		onClick = function()
			store:ungroupSelection()
		end,
	})
	Widgets.button({
		text = "Duplicate",
		parent = actions.content,
		onClick = function()
			store:duplicateSelection()
		end,
	})
	Widgets.button({
		text = "Delete",
		parent = actions.content,
		onClick = function()
			store:deleteSelection()
		end,
	})
end

function PropertiesPanel:_buildSingleSections(node)
	local store = self.store
	if node == store.document then
		-- The root "Screen" is the canvas itself; show document settings.
		self.title.Text = "DESIGN"
		self:_buildDocumentSection()
		return
	end
	local pid = node.id
	local B = self:_makeBuilders(pid)

	-- Sections use explicit order (LayoutOrder) so visual order is independent of
	-- build order: Layer, Arrange, Position, Auto layout, Appearance, Fill, Stroke, Text.
	-- Layer ------------------------------------------------------------
	local layer = self:_section("Layer", 1)
	local _, nameControl = Widgets.row("Name", { parent = layer.content, labelWidth = 64 })
	local nameBox, nameCtrl = Widgets.textInput({
		text = node.name, size = UDim2.new(1, 0, 1, 0),
		onCommit = function(text)
			if text ~= "" then
				store:rename(pid, text)
			end
		end,
	})
	nameBox.Parent = nameControl
	table.insert(self.updaters, function()
		local n = store:getNode(pid)
		if n and not nameBox:IsFocused() then
			nameCtrl.set(n.name)
		end
	end)
	-- Type: convert the object to another kind in place (children + shared
	-- style/geometry are kept; the new kind's defaults fill any missing props).
	local kindOptions = {}
	for _, k in ipairs({ "Frame", "Text", "Button", "Input", "Image", "ImageButton", "Scroll", "Ellipse" }) do
		table.insert(kindOptions, { value = k, text = k })
	end
	local _, typeControl = Widgets.row("Type", { parent = layer.content, labelWidth = 64 })
	local _, setKind = Widgets.dropdown({
		options = kindOptions,
		value = node.kind,
		parent = typeControl,
		size = UDim2.new(1, 0, 1, 0),
		onChange = function(k)
			store:convertNode(pid, k)
		end,
	})
	table.insert(self.updaters, function()
		local n = store:getNode(pid)
		if n then
			setKind(n.kind)
		end
	end)
	B.checkField(layer.content, "Visible", function()
		local n = store:getNode(pid)
		return n and n.props.Visible ~= false
	end, function(v)
		store:setPropCommit(pid, "Visible", v)
	end)
	B.checkField(layer.content, "Locked", function()
		local n = store:getNode(pid)
		return n and n.locked == true
	end, function(v)
		store:setLocked(pid, v)
	end)

	-- Position: the Figma block — Alignment, X/Y (design px), Constraints (dropdowns
	-- + interactive pin pad), Rotation (+ flips). Scale stays under the hood.
	local pal = Theme.palette()
	local fieldH = Theme.metrics.fieldH
	local position = self:_section("Position", 3)
	local pc = position.content
	local subOrder = 0
	local function nextSub()
		subOrder += 1
		return subOrder
	end
	local function subLabel(text)
		Create("TextLabel", {
			Text = text,
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 11,
			TextColor3 = pal.subText,
			TextXAlignment = Enum.TextXAlignment.Left,
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = nextSub(),
			Parent = pc,
		})
	end
	local function ctrlRow(height)
		return Create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, height or fieldH),
			LayoutOrder = nextSub(),
			Parent = pc,
			Children = { Widgets.hlist(4) },
		})
	end
	local function spacer(row, order, px)
		Create("Frame", { BackgroundTransparency = 1, Size = UDim2.fromOffset(px, 1), LayoutOrder = order, Parent = row })
	end

	-- Alignment
	subLabel("Alignment")
	local alignRow = ctrlRow()
	local function alignBtn(icon, mode, lo)
		Widgets.iconButton({ icon = icon, parent = alignRow, layoutOrder = lo, size = fieldH, onClick = function()
			self:_align(pid, mode)
		end })
	end
	alignBtn(Icons.alignLeft, "left", 1)
	alignBtn(Icons.alignHCenter, "hcenter", 2)
	alignBtn(Icons.alignRight, "right", 3)
	spacer(alignRow, 4, 6)
	alignBtn(Icons.alignTop, "top", 5)
	alignBtn(Icons.alignVCenter, "vcenter", 6)
	alignBtn(Icons.alignBottom, "bottom", 7)
	spacer(alignRow, 8, 6)
	Widgets.iconButton({ icon = Icons.distribute, parent = alignRow, layoutOrder = 9, size = fieldH, onClick = function()
		self.store:distributeSelection("y")
	end })

	-- Position X / Y (design px) + "make absolute" button
	subLabel("Position")
	local posRow = ctrlRow()
	-- Figma X/Y is the layer's top-left corner (accounts for AnchorPoint), in design
	-- px. Editing adjusts only Position.Offset so any Scale (constraints) is kept.
	local function getTopLeft(isX)
		local tl = Document.designTopLeft(store.document, pid)
		return isX and tl.X or tl.Y
	end
	local function commitTopLeft(isX, text)
		local nn = store:getNode(pid)
		if not nn then
			return
		end
		local pd = self:_parentDesignSize(pid)
		local ds = self:_designSize(pid)
		local pos = nn.props.Position or UDim2.new()
		local anc = nn.props.AnchorPoint or Vector2.new(0, 0)
		local v = Util.toNumber(text, getTopLeft(isX))
		if isX then
			store:setPropCommit(pid, "Position", UDim2.new(pos.X.Scale, Util.round(v + anc.X * ds.X - pd.X * pos.X.Scale), pos.Y.Scale, pos.Y.Offset))
		else
			store:setPropCommit(pid, "Position", UDim2.new(pos.X.Scale, pos.X.Offset, pos.Y.Scale, Util.round(v + anc.Y * ds.Y - pd.Y * pos.Y.Scale)))
		end
	end
	self:_axisField(posRow, "X", function() return getTopLeft(true) end, function(t) commitTopLeft(true, t) end,
		{ layoutOrder = 1, width = UDim2.new(0.5, -16, 0, fieldH) })
	self:_axisField(posRow, "Y", function() return getTopLeft(false) end, function(t) commitTopLeft(false, t) end,
		{ layoutOrder = 2, width = UDim2.new(0.5, -16, 0, fieldH) })
	Widgets.iconButton({ icon = Icons.absolute, parent = posRow, layoutOrder = 3, size = fieldH, active = true, onClick = function()
		-- Bake the on-canvas pixels into pure offset (absolute position), keeping anchor.
		local nn = store:getNode(pid)
		local pd = self:_parentDesignSize(pid)
		local ud = (nn and nn.props.Position) or UDim2.new()
		store:setPropCommit(pid, "Position", UDim2.new(0, Util.round(pd.X * ud.X.Scale + ud.X.Offset), 0, Util.round(pd.Y * ud.Y.Scale + ud.Y.Offset)))
	end })

	-- Constraints: two dropdowns + the interactive pin pad.
	subLabel("Constraints")
	local conRow = Create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 64), LayoutOrder = nextSub(), Parent = pc })
	local conLeft = Create("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -96, 1, 0), Parent = conRow, Children = { Widgets.vlist(6) } })
	local hOpts = {
		{ value = "left", text = "Left" }, { value = "center", text = "Center" }, { value = "right", text = "Right" },
		{ value = "scale", text = "Scale" }, { value = "stretch", text = "Left & right" },
	}
	local vOpts = {
		{ value = "top", text = "Top" }, { value = "center", text = "Center" }, { value = "bottom", text = "Bottom" },
		{ value = "scale", text = "Scale" }, { value = "stretch", text = "Top & bottom" },
	}
	local hm0, vm0 = self:_constraintModes(pid)
	local _, setHDD = Widgets.dropdown({ options = hOpts, value = hm0, icon = Icons.constrainH, parent = conLeft, size = UDim2.new(1, 0, 0, fieldH + 2), onChange = function(m)
		self.store:setConstraint(pid, "h", m)
	end })
	local _, setVDD = Widgets.dropdown({ options = vOpts, value = vm0, icon = Icons.constrainV, parent = conLeft, size = UDim2.new(1, 0, 0, fieldH + 2), onChange = function(m)
		self.store:setConstraint(pid, "v", m)
	end })
	local padFrame, setPad = Widgets.constraintPad({ parent = conRow, h = hm0, v = vm0, onChange = function(axis, m)
		self.store:setConstraint(pid, axis, m)
	end })
	padFrame.AnchorPoint = Vector2.new(1, 0.5)
	padFrame.Position = UDim2.new(1, 0, 0.5, 0)
	table.insert(self.updaters, function()
		local hm, vm = self:_constraintModes(pid)
		setHDD(hm)
		setVDD(vm)
		setPad(hm, vm)
	end)

	-- Rotation + flips. Figma is counter-clockwise-positive; Roblox is clockwise, so
	-- the field shows/edits the negated value (and rotate-90° turns CCW like Figma).
	subLabel("Rotation")
	local rotRow = ctrlRow()
	self:_axisField(rotRow, Icons.angle, function()
		local nn = store:getNode(pid)
		return -((nn and nn.props.Rotation) or 0)
	end, function(t)
		store:setPropCommit(pid, "Rotation", -Util.toNumber(t, 0))
	end, { layoutOrder = 1, width = UDim2.new(1, -88, 0, fieldH), suffix = "°" })
	Widgets.iconButton({ icon = Icons.rotate, parent = rotRow, layoutOrder = 2, size = fieldH, onClick = function()
		local nn = store:getNode(pid)
		if nn then
			store:setPropCommit(pid, "Rotation", (nn.props.Rotation or 0) - 90)
		end
	end })
	Widgets.iconButton({ icon = Icons.flipH, parent = rotRow, layoutOrder = 3, size = fieldH, onClick = function()
		self.store:flipNode(pid, "h")
	end })
	Widgets.iconButton({ icon = Icons.flipV, parent = rotRow, layoutOrder = 4, size = fieldH, onClick = function()
		self.store:flipNode(pid, "v")
	end })

	-- (Size + sizing modes are merged into the "Auto layout" section below.)

	-- Arrange (z-order) ------------------------------------------------
	local arrange = self:_section("Arrange", 2, false)
	local _, arrControl = Widgets.row("Order", { parent = arrange.content, labelWidth = 64 })
	local function arrBtn(icon, fn)
		Widgets.iconButton({ icon = icon, parent = arrControl, onClick = fn, size = Theme.metrics.fieldH })
	end
	arrBtn(Icons.arrangeBack, function() store:sendToBack(pid) end)
	arrBtn(Icons.arrangeDown, function() store:reorder(pid, -1) end)
	arrBtn(Icons.arrangeUp, function() store:reorder(pid, 1) end)
	arrBtn(Icons.arrangeFront, function() store:bringToFront(pid) end)

	-- (Layout sizing / Flex is now the Width/Height "Fill" mode in the Auto layout section.)

	-- Appearance: corner radius (auto-adds UICorner) + clip content.
	local appearance = self:_section("Appearance", 5)
	B.cornerField(appearance.content, "Corner")
	if Document.canHaveChildren(node) then
		B.checkField(appearance.content, "Clip content", function()
			local n = store:getNode(pid)
			return n and n.props.ClipsDescendants == true
		end, function(v)
			store:setPropCommit(pid, "ClipsDescendants", v)
		end)
	end

	-- Fill: Figma-style type switch (Solid / Gradient / Image) with the matching
	-- editor below. "Image" swaps the node to an image class (handled in the store).
	if node.props.BackgroundColor3 ~= nil or node.className == "Frame" then
		local fill = self:_section("Fill", 6)
		local function fillType(): string
			local n = store:getNode(pid)
			if n and (n.className == "ImageLabel" or n.className == "ImageButton") then
				return "image"
			elseif store:getModifier(pid, "UIGradient") then
				return "gradient"
			end
			return "solid"
		end
		local _, typeControl = Widgets.row("Type", { parent = fill.content, labelWidth = 64 })
		local _, setType = Widgets.segmented({
			parent = typeControl,
			size = UDim2.new(1, 0, 1, 0),
			value = fillType(),
			options = {
				{ value = "solid", text = "Solid" },
				{ value = "gradient", text = "Gradient" },
			},
			onChange = function(t)
				store:setFillType(pid, t)
			end,
		})
		table.insert(self.updaters, function()
			setType(fillType())
		end)

		local active = fillType()
		if active == "image" then
			-- Full legacy image surface: asset(s), tint/opacity, every ScaleType with
			-- its Slice/Tile sub-settings, sprite-sheet rect, resampling, background.
			local function assetField(label, propName)
				local _, control = Widgets.row(label, { parent = fill.content, labelWidth = 64 })
				local box, ctrl = Widgets.textInput({
					text = node.props[propName] or "", placeholder = "rbxassetid://…", size = UDim2.new(1, 0, 1, 0),
					onCommit = function(text)
						store:setPropCommit(pid, propName, text)
					end,
				})
				box.Parent = control
				table.insert(self.updaters, function()
					local n = store:getNode(pid)
					if n and not box:IsFocused() then
						ctrl.set(n.props[propName] or "")
					end
				end)
			end
			assetField("Asset", "Image")
			if node.className == "ImageButton" then
				assetField("Hover img", "HoverImage")
				assetField("Press img", "PressedImage")
			end
			B.colorField(fill.content, "Tint", "ImageColor3")
			B.opacityField(fill.content, "Opacity", "ImageTransparency")
			B.dropdownField(fill.content, "Scale",
				enumOptions(Enum.ScaleType, { "Stretch", "Fit", "Crop", "Tile", "Slice" }), "ScaleType")
			local st = node.props.ScaleType
			if st == Enum.ScaleType.Slice then
				Widgets.button({
					text = "Open slice editor…",
					parent = fill.content,
					size = UDim2.new(1, 0, 0, Theme.metrics.fieldH + 4),
					onClick = function()
						local n = store:getNode(pid)
						if not n then
							return
						end
						SliceEditor.open({
							image = n.props.Image or "",
							rect = (typeof(n.props.SliceCenter) == "Rect") and n.props.SliceCenter or Rect.new(0, 0, 0, 0),
							onCommit = function(rect)
								store:setPropCommit(pid, "SliceCenter", rect)
							end,
						})
					end,
				})
				self:_rectField(fill.content, pid, "SliceCenter")
				B.numField(fill.content, "Slice scale", "SliceScale", { step = 0.01, min = 0.01 })
			elseif st == Enum.ScaleType.Tile then
				B.udim2Field(fill.content, "Tile size", "TileSize")
			end
			B.vector2Field(fill.content, "Rect off", "ImageRectOffset")
			B.vector2Field(fill.content, "Rect size", "ImageRectSize")
			B.dropdownField(fill.content, "Resample",
				enumOptions(Enum.ResamplerMode, { "Default", "Pixelated" }), "ResampleMode")
			B.colorField(fill.content, "Bg color", "BackgroundColor3")
			B.opacityField(fill.content, "Bg opacity", "BackgroundTransparency")
		else
			B.colorField(fill.content, "Color", "BackgroundColor3")
			B.opacityField(fill.content, "Opacity", "BackgroundTransparency")
			if active == "gradient" then
				local mod = store:getModifier(pid, "UIGradient")
				if mod then
					B.numField(fill.content, "Rotation", "Rotation", { targetId = mod.id })
					self:_gradientStop(fill.content, mod.id, "From", 1)
					self:_gradientStop(fill.content, mod.id, "To", 2)
				end
			end
		end
	end

	-- Stroke -----------------------------------------------------------
	local strokeSection = self:_section("Stroke", 7, store:getModifier(pid, "UIStroke") ~= nil)
	self:_modifierToggle(strokeSection.content, pid, "UIStroke", "Stroke", function(mod)
		B.colorField(strokeSection.content, "Color", "Color", mod.id)
		B.numField(strokeSection.content, "Thickness", "Thickness", { targetId = mod.id })
		B.opacityField(strokeSection.content, "Opacity", "Transparency", { targetId = mod.id })
		B.dropdownField(strokeSection.content, "Align",
			enumOptions(Enum.ApplyStrokeMode, { "Border", "Contextual" }), "ApplyStrokeMode", { targetId = mod.id })
		B.dropdownField(strokeSection.content, "Join",
			enumOptions(Enum.LineJoinMode, { "Round", "Bevel", "Miter" }), "LineJoinMode", { targetId = mod.id })
	end)

	-- Text -------------------------------------------------------------
	local inst = node.className
	if inst == "TextLabel" or inst == "TextButton" or inst == "TextBox" then
		local text = self:_section("Text", 8)
		B.textField(text.content, "Text", "Text")
		if inst == "TextBox" then
			B.textField(text.content, "Hint", "PlaceholderText")
		end
		B.colorField(text.content, "Color", "TextColor3")
		B.numField(text.content, "Size", "TextSize")
		self:_fontControls(text.content, pid)
		self:_enumIconRow(text.content, pid, "Align X", "TextXAlignment", {
			{ icon = Icons.alignLeft, value = Enum.TextXAlignment.Left },
			{ icon = Icons.alignHCenter, value = Enum.TextXAlignment.Center },
			{ icon = Icons.alignRight, value = Enum.TextXAlignment.Right },
		})
		self:_enumIconRow(text.content, pid, "Align Y", "TextYAlignment", {
			{ icon = Icons.alignTop, value = Enum.TextYAlignment.Top },
			{ icon = Icons.alignVCenter, value = Enum.TextYAlignment.Center },
			{ icon = Icons.alignBottom, value = Enum.TextYAlignment.Bottom },
		})
		-- Figma text resizing: Auto width / Auto height / Fixed (sets AutomaticSize + wrap).
		local _, rsControl = Widgets.row("Resizing", { parent = text.content, labelWidth = 64 })
		local _, setRS = Widgets.segmented({
			parent = rsControl,
			size = UDim2.new(1, 0, 1, 0),
			value = self:_textSizingMode(pid),
			options = {
				{ value = "auto_width", text = "Auto W" },
				{ value = "auto_height", text = "Auto H" },
				{ value = "fixed", text = "Fixed" },
			},
			onChange = function(m)
				store:setTextSizing(pid, m)
			end,
		})
		table.insert(self.updaters, function()
			setRS(self:_textSizingMode(pid))
		end)
		B.dropdownField(text.content, "Truncate",
			enumOptions(Enum.TextTruncate, { "None", "AtEnd" }), "TextTruncate")
		-- TextScaled conflicts with auto resizing (it scales the text into the box
		-- while auto sizes the box to the text); the store resolves it either way:
		-- enabling Scaled forces Fixed sizing, picking an auto mode clears Scaled.
		B.checkField(text.content, "Scaled", function()
			local n = store:getNode(pid)
			return n and n.props.TextScaled == true
		end, function(v)
			store:setTextScaled(pid, v)
		end)
	end

	-- (Image fill is handled inside the Fill section above.)

	-- Layout (order 4): Size (Fixed/Hug/Fill per axis) + aspect ratio for every node;
	-- flow + padding for containers. Titled "Auto layout" only when a flow is active.
	local hasFlow = store:getModifier(pid, "UIListLayout") or store:getModifier(pid, "UIGridLayout")
	local layoutSection = self:_section(hasFlow and "Auto layout" or "Layout", 4)

	-- Element order: when this node lives in an auto-layout parent, expose controls
	-- to move it within the flow (first / earlier / later / last). Auto-layout order
	-- follows the layer order, so these reorder the node among its siblings.
	do
		local _, parentNode = Document.find(store.document, pid)
		local parentAuto = parentNode
			and parentNode ~= store.document
			and (store:getModifier(parentNode.id, "UIListLayout") or store:getModifier(parentNode.id, "UIGridLayout"))
		if parentAuto then
			local function orderPos(): (number, number)
				local p = store:getParent(pid)
				if not p then
					return 0, 0
				end
				local idx, count = 0, 0
				for _, c in ipairs(p.children) do
					if not Document.isModifier(c) then
						count += 1
						if c.id == pid then
							idx = count
						end
					end
				end
				return idx, count
			end
			local idx, count = orderPos()
			local _, orderControl = Widgets.row("Order", { parent = layoutSection.content, labelWidth = 64 })
			Widgets.iconButton({ icon = Icons.arrangeFront, parent = orderControl, layoutOrder = 1, size = fieldH, onClick = function()
				store:moveLayoutOrder(pid, "first")
			end })
			Widgets.iconButton({ icon = Icons.arrangeUp, parent = orderControl, layoutOrder = 2, size = fieldH, onClick = function()
				store:moveLayoutOrder(pid, "prev")
			end })
			local orderLabel = Create("TextLabel", {
				Text = idx .. " / " .. count,
				BackgroundTransparency = 1,
				FontFace = Theme.font.regular,
				TextSize = 12,
				TextColor3 = Theme.palette().subText,
				TextXAlignment = Enum.TextXAlignment.Center,
				Size = UDim2.fromOffset(44, fieldH),
				LayoutOrder = 3,
				Parent = orderControl,
			})
			Widgets.iconButton({ icon = Icons.arrangeDown, parent = orderControl, layoutOrder = 4, size = fieldH, onClick = function()
				store:moveLayoutOrder(pid, "next")
			end })
			Widgets.iconButton({ icon = Icons.arrangeBack, parent = orderControl, layoutOrder = 5, size = fieldH, onClick = function()
				store:moveLayoutOrder(pid, "last")
			end })
			table.insert(self.updaters, function()
				local i, n = orderPos()
				orderLabel.Text = i .. " / " .. n
			end)
		end
	end

	self:_dimRow(layoutSection.content, pid, "Width", "x")
	self:_dimRow(layoutSection.content, pid, "Height", "y")
	-- Aspect ratio: enabling auto-calculates the ratio from the current W/H.
	B.checkField(layoutSection.content, "Aspect ratio", function()
		return store:getModifier(pid, "UIAspectRatioConstraint") ~= nil
	end, function(v)
		if v then
			local mod = store:ensureModifier(pid, "UIAspectRatioConstraint")
			if mod then
				local es = store:effectiveSize(pid)
				store:setPropCommit(mod.id, "AspectRatio", (es.Y > 0) and Util.round(es.X / es.Y, 4) or 1)
			end
		else
			store:removeModifier(pid, "UIAspectRatioConstraint")
		end
	end)
	do
		local amod = store:getModifier(pid, "UIAspectRatioConstraint")
		if amod then
			B.numField(layoutSection.content, "Ratio", "AspectRatio", { targetId = amod.id })
		end
	end
	if Document.canHaveChildren(node) then
		local function flowType(): string
			if store:getModifier(pid, "UIGridLayout") then
				return "grid"
			end
			local m = store:getModifier(pid, "UIListLayout")
			if m then
				return (m.props.FillDirection == Enum.FillDirection.Horizontal) and "horizontal" or "vertical"
			end
			return "none"
		end
		local ft = flowType()
		local _, flowControl = Widgets.row("Flow", { parent = layoutSection.content, labelWidth = 64 })
		local _, setFlow = Widgets.segmented({
			parent = flowControl,
			size = UDim2.new(1, 0, 1, 0),
			value = ft,
			options = {
				{ value = "none", text = "None" },
				{ value = "vertical", text = "V" },
				{ value = "horizontal", text = "H" },
				{ value = "grid", text = "Grid" },
			},
			onChange = function(f)
				store:setLayoutFlow(pid, f)
			end,
		})
		table.insert(self.updaters, function()
			setFlow(flowType())
		end)

		if ft == "vertical" or ft == "horizontal" then
			local mod = store:getModifier(pid, "UIListLayout")
			local function curAlign()
				local m = store:getNode(mod.id)
				local h = (m and m.props.HorizontalAlignment) or Enum.HorizontalAlignment.Left
				local v = (m and m.props.VerticalAlignment) or Enum.VerticalAlignment.Top
				return h.Name, v.Name
			end
			local ah, av = curAlign()
			local _, alignControl = Widgets.row("Align", { parent = layoutSection.content, labelWidth = 64, height = 58 })
			local _, setGrid = Widgets.alignGrid({ parent = alignControl, h = ah, v = av, onChange = function(h, v)
				store:setProps(mod.id, {
					HorizontalAlignment = (Enum.HorizontalAlignment :: any)[h],
					VerticalAlignment = (Enum.VerticalAlignment :: any)[v],
				})
			end })
			table.insert(self.updaters, function()
				setGrid(curAlign())
			end)
			if ft == "horizontal" then
				B.checkField(layoutSection.content, "Wrap", function()
					local m = store:getNode(mod.id)
					return m and m.props.Wraps == true
				end, function(v)
					store:setPropCommit(mod.id, "Wraps", v)
				end)
			end
			local function getGap()
				local m = store:getNode(mod.id)
				return m and m.props.Padding or UDim.new(0, 0)
			end
			local _, c = Widgets.row("Gap px", { parent = layoutSection.content, labelWidth = 64 })
			local box, ctrl = Widgets.textInput({
				text = Util.fmt(getGap().Offset), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
				scrub = self:_scrub({ min = 0 }),
				onCommit = function(text)
					store:setPropCommit(mod.id, "Padding", UDim.new(0, Util.toNumber(text, getGap().Offset)))
				end,
			})
			box.Parent = c
			table.insert(self.updaters, function()
				if not box:IsFocused() then
					ctrl.set(Util.fmt(getGap().Offset))
				end
			end)
		elseif ft == "grid" then
			local mod = store:getModifier(pid, "UIGridLayout")
			-- Cell size + gap as px (offset), keeping any scale.
			local function gridUDim2(label, prop)
				local function get()
					local m = store:getNode(mod.id)
					return (m and m.props[prop]) or UDim2.new()
				end
				local _, control = Widgets.row(label, { parent = layoutSection.content, labelWidth = 64 })
				local function axis(isX)
					local b2, c2 = Widgets.textInput({
						text = Util.fmt(isX and get().X.Offset or get().Y.Offset),
						align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
						scrub = self:_scrub({ min = 0 }),
						onCommit = function(t)
							local ud = get()
							local n = Util.toNumber(t, isX and ud.X.Offset or ud.Y.Offset)
							store:setPropCommit(mod.id, prop, isX and UDim2.new(ud.X.Scale, n, ud.Y.Scale, ud.Y.Offset)
								or UDim2.new(ud.X.Scale, ud.X.Offset, ud.Y.Scale, n))
						end,
					})
					b2.Parent = control
					table.insert(self.updaters, function()
						if not b2:IsFocused() then
							c2.set(Util.fmt(isX and get().X.Offset or get().Y.Offset))
						end
					end)
				end
				axis(true)
				axis(false)
			end
			gridUDim2("Cell size", "CellSize")
			gridUDim2("Cell gap", "CellPadding")
			B.dropdownField(layoutSection.content, "Fill dir",
				enumOptions(Enum.FillDirection, { "Horizontal", "Vertical" }), "FillDirection", { targetId = mod.id })
			B.dropdownField(layoutSection.content, "Start",
				enumOptions(Enum.StartCorner, { "TopLeft", "TopRight", "BottomLeft", "BottomRight" }), "StartCorner", { targetId = mod.id })
			B.dropdownField(layoutSection.content, "Align X",
				enumOptions(Enum.HorizontalAlignment, { "Left", "Center", "Right" }), "HorizontalAlignment", { targetId = mod.id })
			B.dropdownField(layoutSection.content, "Align Y",
				enumOptions(Enum.VerticalAlignment, { "Top", "Center", "Bottom" }), "VerticalAlignment", { targetId = mod.id })
		end

	end

	-- Padding (simple X/Y + expandable per-side 2×2; auto-manages UIPadding).
	-- Not gated on container-ness: UIPadding is valid on ANY GuiObject (it pads
	-- text content too), and auto-layout objects in particular need it.
	self:_paddingControls(layoutSection.content, pid)

	-- Advanced: the raw scale+offset behind the Figma-style px fields, plus extra
	-- Roblox properties not surfaced elsewhere ("expose everything").
	local advanced = self:_section("Advanced", 9, false)
	B.udim2Field(advanced.content, "Position", "Position")
	B.udim2Field(advanced.content, "Size", "Size")
	B.vector2Field(advanced.content, "Anchor", "AnchorPoint")
	B.numField(advanced.content, "Border px", "BorderSizePixel")
	B.checkField(advanced.content, "Clip", function()
		local n = store:getNode(pid)
		return n and n.props.ClipsDescendants == true
	end, function(v)
		store:setPropCommit(pid, "ClipsDescendants", v)
	end)
	if node.className == "TextButton" or node.className == "ImageButton" then
		B.checkField(advanced.content, "Auto color", function()
			local n = store:getNode(pid)
			return n and n.props.AutoButtonColor == true
		end, function(v)
			store:setPropCommit(pid, "AutoButtonColor", v)
		end)
	end
end

-- A Rect prop (SliceCenter) as two X/Y rows: the min and max corners, in image px.
function PropertiesPanel:_rectField(parent, pid, propName)
	local store = self.store
	local fieldH = Theme.metrics.fieldH
	local function get(): Rect
		local n = store:getNode(pid)
		local v = n and n.props[propName]
		return (typeof(v) == "Rect") and v or Rect.new(0, 0, 0, 0)
	end
	local function commitPart(key: string, text: string)
		local r = get()
		local parts = { minX = r.Min.X, minY = r.Min.Y, maxX = r.Max.X, maxY = r.Max.Y }
		parts[key] = math.max(0, Util.toNumber(text, parts[key]))
		store:setPropCommit(pid, propName, Rect.new(parts.minX, parts.minY, parts.maxX, parts.maxY))
	end
	local w = UDim2.new(0.5, -2, 0, fieldH)
	local _, minControl = Widgets.row("Slice min", { parent = parent, labelWidth = 64 })
	self:_axisField(minControl, "X", function() return get().Min.X end, function(t) commitPart("minX", t) end, { width = w, scrubMin = 0 })
	self:_axisField(minControl, "Y", function() return get().Min.Y end, function(t) commitPart("minY", t) end, { width = w, scrubMin = 0 })
	local _, maxControl = Widgets.row("Slice max", { parent = parent, labelWidth = 64 })
	self:_axisField(maxControl, "X", function() return get().Max.X end, function(t) commitPart("maxX", t) end, { width = w, scrubMin = 0 })
	self:_axisField(maxControl, "Y", function() return get().Max.Y end, function(t) commitPart("maxY", t) end, { width = w, scrubMin = 0 })
end

-- Edit one endpoint color of the default 2-stop gradient.
function PropertiesPanel:_gradientStop(parent, modId, label, index)
	local store = self.store
	local function getSeq()
		local m = store:getNode(modId)
		return m and m.props.Color or ColorSequence.new(Color3.new(1, 1, 1))
	end
	local function getColor()
		local kps = getSeq().Keypoints
		local kp = kps[index] or kps[#kps]
		return kp.Value
	end
	local function setColor(c)
		local kps = getSeq().Keypoints
		local c1 = (index == 1) and c or kps[1].Value
		local c2 = (index == 2) and c or kps[#kps].Value
		store:setProp(modId, "Color", ColorSequence.new(c1, c2))
	end
	local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
	local swatch, setSwatch = Widgets.swatch({ color = getColor(), size = UDim2.new(1, 0, 1, 0) })
	swatch.Parent = control
	swatch.Activated:Connect(function()
		ColorPicker.open(swatch, getColor(), {
			onBegin = function()
				store:record()
			end,
			onChange = function(c)
				setColor(c)
				setSwatch(c)
			end,
		})
	end)
	table.insert(self.updaters, function()
		setSwatch(getColor())
	end)
end

-- Font family + weight as two dropdowns. FontFace is a Font; family is its asset
-- string, recombined with the weight (and existing style) on change.
function PropertiesPanel:_fontControls(parent, pid)
	local store = self.store
	local function getFace(): Font
		local n = store:getNode(pid)
		local f = n and n.props.FontFace
		if typeof(f) == "Font" then
			return f
		end
		return Font.fromEnum(Enum.Font.Gotham)
	end
	local _, famControl = Widgets.row("Font", { parent = parent, labelWidth = 64 })
	local _, setFam = Widgets.dropdown({
		options = FONT_FAMILY_OPTIONS,
		value = getFace().Family,
		parent = famControl,
		size = UDim2.new(1, 0, 1, 0),
		onChange = function(family)
			local cur = getFace()
			store:setPropCommit(pid, "FontFace", Font.new(family, cur.Weight, cur.Style))
		end,
	})
	table.insert(self.updaters, function()
		setFam(getFace().Family)
	end)
	local _, wControl = Widgets.row("Weight", { parent = parent, labelWidth = 64 })
	local _, setW = Widgets.dropdown({
		options = WEIGHT_OPTIONS,
		value = getFace().Weight,
		parent = wControl,
		size = UDim2.new(1, 0, 1, 0),
		onChange = function(weight)
			local cur = getFace()
			store:setPropCommit(pid, "FontFace", Font.new(cur.Family, weight, cur.Style))
		end,
	})
	table.insert(self.updaters, function()
		setW(getFace().Weight)
	end)
end

-- A row of mutually-exclusive icon toggles bound to an enum prop. items =
-- { { icon, value } }; the active button reflects the current value.
function PropertiesPanel:_enumIconRow(parent, pid, label, propName, items)
	local store = self.store
	local function get()
		local n = store:getNode(pid)
		return n and n.props[propName]
	end
	local _, control = Widgets.row(label, { parent = parent, labelWidth = 64 })
	local refreshers = {}
	for _, it in ipairs(items) do
		local _, refresh = Widgets.iconButton({
			icon = it.icon,
			parent = control,
			size = Theme.metrics.fieldH,
			active = get() == it.value,
			onClick = function()
				store:setPropCommit(pid, propName, it.value)
			end,
		})
		table.insert(refreshers, { refresh = refresh, value = it.value })
	end
	table.insert(self.updaters, function()
		local v = get()
		for _, r in ipairs(refreshers) do
			r.refresh(v == r.value)
		end
	end)
end

-- One-shot align: move the object to the parent edge/center by adjusting the
-- Position OFFSET only (keeps AnchorPoint + Scale, so it does NOT turn into a
-- constraint — that's the Constraints control's job). Pure placement, like Figma.
function PropertiesPanel:_align(pid, mode)
	local store = self.store
	local n = store:getNode(pid)
	if not n then
		return
	end
	local pd = self:_parentDesignSize(pid)
	local ds = self:_designSize(pid)
	local tl = Document.designTopLeft(store.document, pid)
	local pos = n.props.Position or UDim2.new()
	local anc = n.props.AnchorPoint or Vector2.new(0, 0)
	local newLeft, newTop = tl.X, tl.Y
	if mode == "left" then
		newLeft = 0
	elseif mode == "hcenter" then
		newLeft = (pd.X - ds.X) / 2
	elseif mode == "right" then
		newLeft = pd.X - ds.X
	elseif mode == "top" then
		newTop = 0
	elseif mode == "vcenter" then
		newTop = (pd.Y - ds.Y) / 2
	elseif mode == "bottom" then
		newTop = pd.Y - ds.Y
	end
	-- Convert the target top-left to a Position offset, preserving Scale + Anchor.
	local offX = newLeft + anc.X * ds.X - pd.X * pos.X.Scale
	local offY = newTop + anc.Y * ds.Y - pd.Y * pos.Y.Scale
	store:setPropCommit(pid, "Position", UDim2.new(pos.X.Scale, Util.round(offX), pos.Y.Scale, Util.round(offY)))
end

function PropertiesPanel:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
end

return PropertiesPanel
