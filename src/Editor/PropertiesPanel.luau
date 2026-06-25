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
local Util = require(FigBlox.Core.Util)
local Document = require(FigBlox.Core.Document)

local PropertiesPanel = {}
PropertiesPanel.__index = PropertiesPanel

local FONT_OPTIONS = {
	{ text = "Gotham", value = Font.fromEnum(Enum.Font.Gotham) },
	{ text = "Gotham Medium", value = Font.fromEnum(Enum.Font.GothamMedium) },
	{ text = "Gotham Bold", value = Font.fromEnum(Enum.Font.GothamBold) },
	{ text = "Source Sans", value = Font.fromEnum(Enum.Font.SourceSans) },
	{ text = "Source Sans Bold", value = Font.fromEnum(Enum.Font.SourceSansBold) },
	{ text = "Roboto Mono", value = Font.fromEnum(Enum.Font.RobotoMono) },
	{ text = "Fredoka One", value = Font.fromEnum(Enum.Font.FredokaOne) },
	{ text = "Bangers", value = Font.fromEnum(Enum.Font.Bangers) },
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
		onCommit = function(text)
			local size = store:getCanvasSize()
			store:setCanvasSize(Vector2.new(math.max(16, Util.toNumber(text, size.X)), size.Y))
		end,
	})
	local hBox, hCtrl = Widgets.textInput({
		text = Util.fmt(cs.Y), align = Enum.TextXAlignment.Center, size = UDim2.new(0.5, -2, 1, 0),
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

	local presets = self:_section("Device presets", 2, false)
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
	local actions = self:_section("Selection", 1)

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
	local order = 0
	local function nextOrder()
		order += 1
		return order
	end

	-- Layer ------------------------------------------------------------
	local layer = self:_section("Layer", nextOrder())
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

	-- Transform --------------------------------------------------------
	local transform = self:_section("Transform", nextOrder())
	B.udim2Field(transform.content, "Position", "Position")
	B.udim2Field(transform.content, "Size", "Size")
	B.vector2Field(transform.content, "Anchor", "AnchorPoint")
	B.numField(transform.content, "Rotation", "Rotation")

	-- Arrange ----------------------------------------------------------
	local arrange = self:_section("Arrange", nextOrder(), false)
	local _, arrControl = Widgets.row("Order", { parent = arrange.content, labelWidth = 64 })
	local function arrBtn(icon, fn)
		Widgets.iconButton({ icon = icon, parent = arrControl, onClick = fn, size = Theme.metrics.fieldH })
	end
	arrBtn(Icons.arrangeBack, function() store:sendToBack(pid) end)
	arrBtn(Icons.arrangeDown, function() store:reorder(pid, -1) end)
	arrBtn(Icons.arrangeUp, function() store:reorder(pid, 1) end)
	arrBtn(Icons.arrangeFront, function() store:bringToFront(pid) end)

	local _, alignControl = Widgets.row("Align", { parent = arrange.content, labelWidth = 64 })
	local function alignBtn(icon, mode)
		Widgets.iconButton({
			icon = icon, parent = alignControl, size = Theme.metrics.fieldH,
			onClick = function()
				self:_align(pid, mode)
			end,
		})
	end
	alignBtn(Icons.alignLeft, "left")
	alignBtn(Icons.alignHCenter, "hcenter")
	alignBtn(Icons.alignRight, "right")
	alignBtn(Icons.alignTop, "top")
	alignBtn(Icons.alignVCenter, "vcenter")
	alignBtn(Icons.alignBottom, "bottom")

	-- Fill -------------------------------------------------------------
	if node.props.BackgroundColor3 ~= nil or node.className == "Frame" then
		local fill = self:_section("Fill", nextOrder())
		B.colorField(fill.content, "Color", "BackgroundColor3")
		B.sliderField(fill.content, "Opacity", "BackgroundTransparency", 0, 1, { step = 0.01 })
		self:_modifierToggle(fill.content, pid, "UIGradient", "Gradient", function(mod)
			-- Full ColorSequence editing is Phase 2; expose rotation + the two
			-- endpoint colors of the default 2-stop gradient.
			B.numField(fill.content, "Rotation", "Rotation", { targetId = mod.id })
			self:_gradientStop(fill.content, mod.id, "From", 1)
			self:_gradientStop(fill.content, mod.id, "To", 2)
		end)
	end

	-- Stroke -----------------------------------------------------------
	local strokeSection = self:_section("Stroke", nextOrder(), store:getModifier(pid, "UIStroke") ~= nil)
	self:_modifierToggle(strokeSection.content, pid, "UIStroke", "Stroke", function(mod)
		B.colorField(strokeSection.content, "Color", "Color", mod.id)
		B.numField(strokeSection.content, "Thickness", "Thickness", { targetId = mod.id })
		B.sliderField(strokeSection.content, "Opacity", "Transparency", 0, 1, { step = 0.01, targetId = mod.id })
	end)

	-- Corner -----------------------------------------------------------
	local cornerSection = self:_section("Corner radius", nextOrder(), store:getModifier(pid, "UICorner") ~= nil)
	self:_modifierToggle(cornerSection.content, pid, "UICorner", "Rounded", function(mod)
		local function get()
			local m = store:getNode(mod.id)
			return m and m.props.CornerRadius or UDim.new(0, 0)
		end
		local _, control = Widgets.row("Radius px", { parent = cornerSection.content, labelWidth = 90 })
		local box, ctrl = Widgets.textInput({
			text = Util.fmt(get().Offset), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
			onCommit = function(text)
				store:setPropCommit(mod.id, "CornerRadius", UDim.new(get().Scale, Util.toNumber(text, get().Offset)))
			end,
		})
		box.Parent = control
		table.insert(self.updaters, function()
			if not box:IsFocused() then
				ctrl.set(Util.fmt(get().Offset))
			end
		end)
	end)

	-- Text -------------------------------------------------------------
	local inst = node.className
	if inst == "TextLabel" or inst == "TextButton" or inst == "TextBox" then
		local text = self:_section("Text", nextOrder())
		B.textField(text.content, "Text", "Text")
		if inst == "TextBox" then
			B.textField(text.content, "Hint", "PlaceholderText")
		end
		B.colorField(text.content, "Color", "TextColor3")
		B.numField(text.content, "Size", "TextSize")
		B.dropdownField(text.content, "Font", FONT_OPTIONS, "FontFace")
		B.dropdownField(text.content, "Align X",
			enumOptions(Enum.TextXAlignment, { "Left", "Center", "Right" }), "TextXAlignment")
		B.dropdownField(text.content, "Align Y",
			enumOptions(Enum.TextYAlignment, { "Top", "Center", "Bottom" }), "TextYAlignment")
		B.checkField(text.content, "Wrapped", function()
			local n = store:getNode(pid)
			return n and n.props.TextWrapped == true
		end, function(v)
			store:setPropCommit(pid, "TextWrapped", v)
		end)
		B.checkField(text.content, "Scaled", function()
			local n = store:getNode(pid)
			return n and n.props.TextScaled == true
		end, function(v)
			store:setPropCommit(pid, "TextScaled", v)
		end)
	end

	-- Image ------------------------------------------------------------
	if inst == "ImageLabel" or inst == "ImageButton" then
		local image = self:_section("Image", nextOrder())
		local _, control = Widgets.row("Asset", { parent = image.content, labelWidth = 64 })
		local box, ctrl = Widgets.textInput({
			text = node.props.Image or "", placeholder = "rbxassetid://…", size = UDim2.new(1, 0, 1, 0),
			onCommit = function(text)
				store:setPropCommit(pid, "Image", text)
			end,
		})
		box.Parent = control
		table.insert(self.updaters, function()
			local n = store:getNode(pid)
			if n and not box:IsFocused() then
				ctrl.set(n.props.Image or "")
			end
		end)
		B.colorField(image.content, "Tint", "ImageColor3")
		B.sliderField(image.content, "Opacity", "ImageTransparency", 0, 1, { step = 0.01 })
		B.dropdownField(image.content, "Scale",
			enumOptions(Enum.ScaleType, { "Stretch", "Fit", "Crop", "Tile" }), "ScaleType")
	end

	-- Auto layout & padding (containers) -------------------------------
	if Document.canHaveChildren(node) then
		local layoutSection = self:_section("Auto layout", nextOrder(), store:getModifier(pid, "UIListLayout") ~= nil)
		self:_modifierToggle(layoutSection.content, pid, "UIListLayout", "List", function(mod)
			B.dropdownField(layoutSection.content, "Direction",
				enumOptions(Enum.FillDirection, { "Vertical", "Horizontal" }), "FillDirection", { targetId = mod.id })
			B.dropdownField(layoutSection.content, "Align X",
				enumOptions(Enum.HorizontalAlignment, { "Left", "Center", "Right" }), "HorizontalAlignment", { targetId = mod.id })
			B.dropdownField(layoutSection.content, "Align Y",
				enumOptions(Enum.VerticalAlignment, { "Top", "Center", "Bottom" }), "VerticalAlignment", { targetId = mod.id })
			local function getPad()
				local m = store:getNode(mod.id)
				return m and m.props.Padding or UDim.new(0, 0)
			end
			local _, c = Widgets.row("Gap px", { parent = layoutSection.content, labelWidth = 64 })
			local box, ctrl = Widgets.textInput({
				text = Util.fmt(getPad().Offset), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
				onCommit = function(text)
					store:setPropCommit(mod.id, "Padding", UDim.new(0, Util.toNumber(text, getPad().Offset)))
				end,
			})
			box.Parent = c
			table.insert(self.updaters, function()
				if not box:IsFocused() then
					ctrl.set(Util.fmt(getPad().Offset))
				end
			end)
		end)

		local padSection = self:_section("Padding", nextOrder(), store:getModifier(pid, "UIPadding") ~= nil)
		self:_modifierToggle(padSection.content, pid, "UIPadding", "Padding", function(mod)
			local function padField(label, propName)
				local function get()
					local m = store:getNode(mod.id)
					return m and m.props[propName] or UDim.new(0, 0)
				end
				local _, c = Widgets.row(label, { parent = padSection.content, labelWidth = 64 })
				local box, ctrl = Widgets.textInput({
					text = Util.fmt(get().Offset), align = Enum.TextXAlignment.Center, size = UDim2.new(1, 0, 1, 0),
					onCommit = function(text)
						store:setPropCommit(mod.id, propName, UDim.new(0, Util.toNumber(text, get().Offset)))
					end,
				})
				box.Parent = c
				table.insert(self.updaters, function()
					if not box:IsFocused() then
						ctrl.set(Util.fmt(get().Offset))
					end
				end)
			end
			padField("Top", "PaddingTop")
			padField("Bottom", "PaddingBottom")
			padField("Left", "PaddingLeft")
			padField("Right", "PaddingRight")
		end)
	end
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

function PropertiesPanel:_align(pid, mode)
	local store = self.store
	store:action(function()
		local n = store:getNode(pid)
		if not n then
			return
		end
		local pos = n.props.Position or UDim2.new()
		local anc = n.props.AnchorPoint or Vector2.new(0, 0)
		if mode == "left" then
			anc = Vector2.new(0, anc.Y)
			pos = UDim2.new(0, 0, pos.Y.Scale, pos.Y.Offset)
		elseif mode == "hcenter" then
			anc = Vector2.new(0.5, anc.Y)
			pos = UDim2.new(0.5, 0, pos.Y.Scale, pos.Y.Offset)
		elseif mode == "right" then
			anc = Vector2.new(1, anc.Y)
			pos = UDim2.new(1, 0, pos.Y.Scale, pos.Y.Offset)
		elseif mode == "top" then
			anc = Vector2.new(anc.X, 0)
			pos = UDim2.new(pos.X.Scale, pos.X.Offset, 0, 0)
		elseif mode == "vcenter" then
			anc = Vector2.new(anc.X, 0.5)
			pos = UDim2.new(pos.X.Scale, pos.X.Offset, 0.5, 0)
		elseif mode == "bottom" then
			anc = Vector2.new(anc.X, 1)
			pos = UDim2.new(pos.X.Scale, pos.X.Offset, 1, 0)
		end
		n.props.AnchorPoint = anc
		n.props.Position = pos
	end)
end

function PropertiesPanel:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
end

return PropertiesPanel
