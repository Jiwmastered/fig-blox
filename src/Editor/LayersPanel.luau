-- LayersPanel: the docked tree browser. Click to select (Shift to multi-select),
-- double-click a name to rename, toggle visibility / lock, expand/collapse, and
-- reveal modifier nodes (UICorner, UIStroke, ...) with the header toggle.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Icons = require(FigBlox.UI.Icons)
local Document = require(FigBlox.Core.Document)
local NodeTypes = require(FigBlox.Core.NodeTypes)
local Keys = require(FigBlox.UI.Keys)

local TextService = game:GetService("TextService")

-- Measure a row name's pixel width (row font is Gotham 13) so the tree's canvas is
-- exactly wide enough to horizontally scroll long / deeply-nested names into view.
local function nameWidth(name: string): number
	local ok, size = pcall(function()
		return TextService:GetTextSize(name, 13, Enum.Font.Gotham, Vector2.new(10000, 100))
	end)
	return ok and size.X or #name * 7
end

-- Per-kind accent colors so the tree reads at a glance (Figma color-codes object
-- types similarly). Modifiers are muted; unknown kinds fall back to neutral.
local KIND_COLORS = {
	Screen = Color3.fromRGB(150, 156, 164),
	Frame = Color3.fromRGB(94, 160, 255),
	Ellipse = Color3.fromRGB(236, 130, 200),
	Text = Color3.fromRGB(106, 196, 122),
	Button = Color3.fromRGB(178, 140, 255),
	Input = Color3.fromRGB(96, 200, 220),
	Image = Color3.fromRGB(245, 168, 96),
	ImageButton = Color3.fromRGB(245, 168, 96),
	Scroll = Color3.fromRGB(120, 150, 245),
}
local function kindColor(node): Color3
	if Document.isModifier(node) then
		return Color3.fromRGB(135, 138, 146)
	end
	return KIND_COLORS[node.kind] or Color3.fromRGB(150, 156, 164)
end

local LayersPanel = {}
LayersPanel.__index = LayersPanel

function LayersPanel.new(container: Instance, store)
	local self = setmetatable({ store = store, rows = {}, nameLabels = {}, _ordered = {}, filter = "" }, LayersPanel)
	self.container = container
	local pal = Theme.palette()
	local searchH = 28

	local header = Create("Frame", {
		BackgroundColor3 = pal.headerBg,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, Theme.metrics.headerH),
		Parent = container,
		Children = { Widgets.padding({ left = 10, right = 6 }) },
	})
	Create("TextLabel", {
		Text = "LAYERS",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 12,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -30, 1, 0),
		Parent = header,
	})
	local modToggle = Widgets.iconButton({
		icon = Icons.modifiers,
		flat = true,
		active = store.showModifiers,
		parent = header,
		size = Theme.metrics.headerH - 10,
		onClick = function()
			store:setShowModifiers(not store.showModifiers)
		end,
	})
	modToggle.AnchorPoint = Vector2.new(1, 0.5)
	modToggle.Position = UDim2.new(1, -2, 0.5, 0)

	-- Search / filter bar.
	local searchBar = Create("Frame", {
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, Theme.metrics.headerH),
		Size = UDim2.new(1, 0, 0, searchH),
		Parent = container,
		Children = { Widgets.padding({ left = 6, right = 6, top = 3, bottom = 3 }) },
	})
	local searchBox = Widgets.textInput({
		placeholder = "Search layers",
		parent = searchBar,
		size = UDim2.fromScale(1, 1),
	})
	searchBox:GetPropertyChangedSignal("Text"):Connect(function()
		self.filter = searchBox.Text
		self:rebuild()
	end)

	self.scroller = Widgets.scroller({
		parent = container,
		size = UDim2.new(1, 0, 1, -(Theme.metrics.headerH + searchH)),
	})
	self.scroller.Position = UDim2.fromOffset(0, Theme.metrics.headerH + searchH)
	-- Scroll on both axes: deeply-nested / long names widen rows past the panel,
	-- and the canvas grows to fit so they can be scrolled to horizontally.
	self.scroller.ScrollingDirection = Enum.ScrollingDirection.XY
	self.scroller.AutomaticCanvasSize = Enum.AutomaticSize.XY
	Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = self.scroller,
	})
	Create("UIPadding", { PaddingBottom = UDim.new(0, 24), Parent = self.scroller })

	-- Drag-and-drop drop indicator (insertion line / reparent highlight). Sits on
	-- top of the rows; positions are computed in container-local pixels.
	self.indicator = Create("Frame", {
		Name = "DropIndicator",
		BackgroundTransparency = 1,
		Active = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 50,
		Visible = false,
		Parent = container,
	})

	self._viewSig = ""
	self:rebuild()

	self._sub = store:subscribe(function(tag)
		if tag == "document" then
			self:rebuild()
		elseif tag == "selection" then
			self:_revealSelection()
			self:_repaint()
		elseif tag == "hover" then
			self:_repaint()
		elseif tag == "view" then
			local sig = self:_viewSignature()
			if sig ~= self._viewSig then
				self:rebuild()
			end
		end
	end)

	return self
end

-- Reveal (auto-expand ancestors of) the primary selection and scroll it into view.
function LayersPanel:_revealSelection()
	local primary = self.store:primary()
	if not primary then
		return
	end
	-- May trigger a rebuild via the "view" tag; rows are valid again afterwards.
	self.store:revealNode(primary.id)
	task.defer(function()
		local row = self.rows[primary.id]
		if not row or not row.Parent then
			return
		end
		local rowH = Theme.metrics.rowH
		local y = (row.LayoutOrder - 1) * rowH
		local viewH = self.scroller.AbsoluteWindowSize.Y
		if viewH <= 0 then
			return
		end
		local cur = self.scroller.CanvasPosition.Y
		if y < cur then
			self.scroller.CanvasPosition = Vector2.new(0, y)
		elseif y + rowH > cur + viewH then
			self.scroller.CanvasPosition = Vector2.new(0, y + rowH - viewH)
		end
	end)
end

function LayersPanel:_viewSignature(): string
	local keys = {}
	for id, v in pairs(self.store.expanded) do
		if v then
			table.insert(keys, id)
		end
	end
	table.sort(keys)
	return (self.store.showModifiers and "M|" or "_|") .. table.concat(keys, ",")
end

-- Repaint every row's background from selection + hover state (cheap; no rebuild).
function LayersPanel:_repaint()
	local pal = Theme.palette()
	local hovered = self.store.hovered
	for id, row in pairs(self.rows) do
		if self.store:isSelected(id) then
			row.BackgroundColor3 = pal.selected
			row.BackgroundTransparency = 0
		elseif id == hovered then
			row.BackgroundColor3 = pal.itemHover
			row.BackgroundTransparency = 0
		else
			row.BackgroundColor3 = pal.panelBg
			row.BackgroundTransparency = 1
		end
	end
end

function LayersPanel:_hasVisibleChildren(node): boolean
	for _, child in ipairs(node.children) do
		if self.store.showModifiers or not Document.isModifier(child) then
			return true
		end
	end
	return false
end

function LayersPanel:_startRename(node, nameLabel: TextLabel)
	local pal = Theme.palette()
	nameLabel.Visible = false
	local box = Create("TextBox", {
		Text = node.name,
		FontFace = Theme.font.regular,
		TextSize = 13,
		TextColor3 = pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		BackgroundColor3 = pal.inputBg,
		ClearTextOnFocus = false,
		Position = nameLabel.Position,
		Size = nameLabel.Size,
		ZIndex = 5,
		Parent = nameLabel.Parent,
		Children = { Widgets.corner(3), Widgets.padding({ left = 3 }) },
	})
	box:CaptureFocus()
	box.FocusLost:Connect(function()
		local newName = box.Text
		if newName ~= "" then
			self.store:rename(node.id, newName)
		end
		box:Destroy()
	end)
end

function LayersPanel:_buildRow(node, depth: number, order: number, isRoot: boolean)
	local store = self.store
	local pal = Theme.palette()
	local def = NodeTypes.get(node.kind)
	local indent = 8 + depth * Theme.metrics.indent
	local selected = store:isSelected(node.id)
	local hidden = node.props.Visible == false

	-- Rows are a fixed offset width so the scroller has a real horizontal extent
	-- (scale-1 rows can't scroll horizontally — they'd track the window, not the
	-- canvas). Track the widest row's content; rebuild sets every row to that width
	-- so backgrounds fill the full scrollable width uniformly.
	local panelW = self._panelW or 240
	local contentW = indent + 26 + nameWidth(node.name) + 12
	self._maxRowW = math.max(self._maxRowW or panelW, contentW)
	local row = Create("TextButton", {
		Name = node.name,
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = selected and pal.selected or pal.panelBg,
		BackgroundTransparency = selected and 0 or 1,
		Size = UDim2.new(0, panelW, 0, Theme.metrics.rowH),
		LayoutOrder = order,
		Parent = self.scroller,
	})
	self.rows[node.id] = row

	-- Indent guide rails: a faint vertical line per ancestor depth level. Per-row
	-- 1px lines at the same x line up across rows into continuous nesting rails.
	for k = 1, depth do
		Create("Frame", {
			BackgroundColor3 = pal.dimText,
			BackgroundTransparency = 0.6,
			BorderSizePixel = 0,
			Position = UDim2.fromOffset(8 + (k - 1) * Theme.metrics.indent + 3, 0),
			Size = UDim2.new(0, 1, 1, 0),
			Parent = row,
		})
	end

	-- Hover is reported to the store so the canvas highlights the same node (and
	-- vice-versa); _repaint paints the row from store.hovered. MouseMoved (not
	-- MouseEnter) always targets the row actually under the cursor, so the
	-- highlighted row can't drift out of sync with the pointer.
	row.MouseMoved:Connect(function()
		store:setHover(node.id)
	end)
	row.MouseLeave:Connect(function()
		if store.hovered == node.id then
			store:setHover(nil)
		end
	end)

	-- Right-click: context menu (selects the row first if it wasn't selected).
	row.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			self:_openContextMenu(node, input.Position.X, input.Position.Y)
		end
	end)

	-- expand/collapse arrow
	if self:_hasVisibleChildren(node) then
		local arrow = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(indent - 14, 0),
			Size = UDim2.fromOffset(16, Theme.metrics.rowH),
			Parent = row,
		})
		local chev = (store:isExpanded(node.id) and Icons.chevronDown or Icons.chevronRight)(pal.subText)
		chev.Size = UDim2.fromScale(0.55, 0.55)
		chev.Parent = arrow
		arrow.Activated:Connect(function()
			store:toggleExpanded(node.id)
		end)
	end

	-- type icon, tinted by node kind for at-a-glance color coding
	local iconSlot = Create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(indent + 6, 0),
		Size = UDim2.fromOffset(16, Theme.metrics.rowH),
		Parent = row,
	})
	-- Auto-layout frames read as a list/grid in teal so they stand out from plain frames.
	local list, grid = false, false
	for _, c in ipairs(node.children) do
		if c.className == "UIListLayout" then
			list = true
		elseif c.className == "UIGridLayout" then
			grid = true
		end
	end
	local iconFn, iconColor
	if grid or list then
		iconFn = grid and Icons.grid or Icons.list
		iconColor = Color3.fromRGB(110, 205, 170)
	else
		iconFn = (def and Icons.get(def.icon)) or Icons.frame
		iconColor = kindColor(node)
	end
	iconFn(iconColor).Parent = iconSlot

	-- name
	local nameLabel = Create("TextLabel", {
		Text = node.name,
		BackgroundTransparency = 1,
		FontFace = isRoot and Theme.font.medium or Theme.font.regular,
		TextSize = 13,
		TextColor3 = hidden and pal.dimText or pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		-- No truncation: the row is wide enough for the full name, revealed by
		-- horizontal scroll (the pinned eye/lock float over the far end at rest).
		Position = UDim2.fromOffset(indent + 26, 0),
		Size = UDim2.new(1, -(indent + 26) - 8, 1, 0),
		Parent = row,
	})
	self.nameLabels[node.id] = nameLabel

	-- visibility + lock toggles (not on the root). Pinned to the panel's right edge
	-- (fixed offset, not the row's right) so they stay put when rows are wider than
	-- the panel; scrolling right slides them off to reveal the rest of the name.
	if not isRoot then
		local eye = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(panelW - 50, 0),
			Size = UDim2.fromOffset(20, Theme.metrics.rowH),
			ZIndex = 2,
			Parent = row,
		})
		;(hidden and Icons.eyeOff or Icons.eye)(hidden and pal.dimText or pal.subText).Parent = eye
		eye.Activated:Connect(function()
			store:toggleVisible(node.id)
		end)

		local lock = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(panelW - 26, 0),
			Size = UDim2.fromOffset(20, Theme.metrics.rowH),
			ZIndex = 2,
			Parent = row,
		})
		;(node.locked and Icons.lock or Icons.unlock)(node.locked and pal.text or pal.dimText).Parent = lock
		lock.Activated:Connect(function()
			store:setLocked(node.id, not node.locked)
		end)
	end

	-- Left-press gesture: selection (Figma tree semantics — Shift=range, Ctrl=toggle,
	-- plain=select-only), double-click rename, and drag-to-reorder/reparent.
	local lastClick = 0
	row.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local startPos = Vector2.new(input.Position.X, input.Position.Y)
		local now = os.clock()
		local isDouble = now - lastClick < 0.32
		lastClick = now

		local shift = Keys.shift()
		local ctrl = Keys.ctrl()

		if isDouble and store:isSelected(node.id) and not shift and not ctrl then
			self:_startRename(node, nameLabel)
			return
		end

		-- Select on press; defer collapsing a multi-selection to a no-drag release
		-- so the whole selection can be dragged as a group.
		local pendingSelectOnly = false
		if shift then
			store:selectRange(node.id)
		elseif ctrl then
			store:toggleSelection(node.id)
		elseif store:isSelected(node.id) and #store.selection > 1 then
			pendingSelectOnly = true
		else
			store:syncContextTo(node.id)
			store:selectOnly(node.id)
		end

		local moved = false
		Drag.begin(input, function(pos)
			if not moved and (pos - startPos).Magnitude < 4 then
				return
			end
			moved = true
			self:_updateDropIndicator(pos.Y, node)
		end, function()
			self:_clearDropIndicator()
			if moved then
				self:_performDrop(node)
			elseif pendingSelectOnly then
				store:syncContextTo(node.id)
				store:selectOnly(node.id)
			end
		end)
	end)
end

-- Drag-and-drop ----------------------------------------------------------

-- Resolve a pointer Y (widget-space px) to a drop target. Returns
-- { parentId, index, mode = "before"|"after"|"into", depth } or nil.
function LayersPanel:_resolveDrop(pointerY: number)
	local rowH = Theme.metrics.rowH
	for _, entry in ipairs(self._ordered) do
		local row = self.rows[entry.node.id]
		if row and row.Parent then
			local top = row.AbsolutePosition.Y
			if pointerY >= top and pointerY < top + rowH then
				local frac = (pointerY - top) / rowH
				local node, parent = entry.node, entry.parent
				if node == self.store.document then
					return { parentId = node.id, index = nil, mode = "into", depth = entry.depth }
				end
				if Document.canHaveChildren(node) and frac > 0.25 and frac < 0.75 then
					return { parentId = node.id, index = nil, mode = "into", depth = entry.depth + 1 }
				elseif frac < 0.5 then
					return { parentId = parent.id, index = Document.indexOfChild(parent, node), mode = "before", depth = entry.depth }
				else
					return { parentId = parent.id, index = (Document.indexOfChild(parent, node) or 0) + 1, mode = "after", depth = entry.depth }
				end
			end
		end
	end
	return nil
end

function LayersPanel:_updateDropIndicator(pointerY: number, draggedNode)
	local drop = self:_resolveDrop(pointerY)
	-- Reject dropping a node into its own subtree (the move would be a no-op anyway).
	if drop and Document.isAncestor(self.store.document, draggedNode.id, drop.parentId) then
		drop = nil
	end
	self._drop = drop
	self.indicator:ClearAllChildren()
	if not drop then
		self.indicator.Visible = false
		return
	end
	self.indicator.Visible = true
	local pal = Theme.palette()
	local cAbs = self.container.AbsolutePosition
	if drop.mode == "into" then
		local row = self.rows[drop.parentId]
		if row then
			Create("Frame", {
				Position = UDim2.fromOffset(0, row.AbsolutePosition.Y - cAbs.Y),
				Size = UDim2.new(1, 0, 0, Theme.metrics.rowH),
				BackgroundColor3 = pal.accent,
				BackgroundTransparency = 0.85,
				BorderSizePixel = 0,
				ZIndex = 50,
				Parent = self.indicator,
				Children = { Widgets.stroke(pal.accent, 1.5) },
			})
		end
	else
		-- Insertion line between rows, indented to the target depth.
		local row = self:_rowForDrop(drop)
		local y
		if drop.mode == "before" and row then
			y = row.AbsolutePosition.Y - cAbs.Y
		elseif row then
			y = row.AbsolutePosition.Y - cAbs.Y + Theme.metrics.rowH
		else
			y = 0
		end
		local indent = 8 + drop.depth * Theme.metrics.indent
		Create("Frame", {
			Position = UDim2.fromOffset(indent, y - 1),
			Size = UDim2.new(1, -indent - 4, 0, 2),
			BackgroundColor3 = pal.accent,
			BorderSizePixel = 0,
			ZIndex = 51,
			Parent = self.indicator,
		})
	end
end

-- Find a representative row for a before/after insertion line.
function LayersPanel:_rowForDrop(drop)
	local parent = self.store:getNode(drop.parentId)
	if not parent or not drop.index then
		return nil
	end
	local refChild = parent.children[drop.mode == "before" and drop.index or (drop.index - 1)]
	return refChild and self.rows[refChild.id] or nil
end

function LayersPanel:_clearDropIndicator()
	self.indicator:ClearAllChildren()
	self.indicator.Visible = false
end

function LayersPanel:_performDrop(draggedNode)
	local drop = self._drop
	self._drop = nil
	if not drop then
		return
	end
	local store = self.store
	local ids = store:isSelected(draggedNode.id) and table.clone(store.selection) or { draggedNode.id }

	-- Skip an effective no-op single reorder (drop right where it already is).
	if #ids == 1 and drop.mode ~= "into" then
		local _, parent, index = Document.find(store.document, ids[1])
		if parent and parent.id == drop.parentId and index and (drop.index == index or drop.index == index + 1) then
			return
		end
	end
	store:moveNodes(ids, drop.parentId, drop.index)
end

function LayersPanel:_openContextMenu(node, absX: number, absY: number)
	local store = self.store
	if not store:isSelected(node.id) then
		store:syncContextTo(node.id)
		store:selectOnly(node.id)
	end
	local isRoot = node == store.document
	local notRoot = not isRoot
	local single = #store.selection <= 1
	local items = {
		{ label = "Rename", shortcut = "F2", enabled = notRoot and single, onClick = function()
			local nl = self.nameLabels[node.id]
			if nl then
				self:_startRename(node, nl)
			end
		end },
		{ label = "Duplicate", shortcut = "Ctrl+D", enabled = notRoot, onClick = function()
			store:duplicateSelection()
		end },
		{ divider = true },
		{ label = "Copy", shortcut = "Ctrl+C", enabled = notRoot, onClick = function()
			store:copySelection()
		end },
		{ label = "Cut", shortcut = "Ctrl+X", enabled = notRoot, onClick = function()
			store:cutSelection()
		end },
		{ label = "Paste", shortcut = "Ctrl+V", enabled = store:hasClipboard(), onClick = function()
			store:paste()
		end },
		{ label = "Copy properties", shortcut = "Ctrl+Alt+C", enabled = notRoot, onClick = function()
			store:copyProperties()
		end },
		{ label = "Paste properties", shortcut = "Ctrl+Alt+V", enabled = store:hasPropertyClipboard() and notRoot, onClick = function()
			store:pasteProperties()
		end },
		{ divider = true },
		{ label = "Group selection", shortcut = "Ctrl+G", enabled = notRoot, onClick = function()
			store:groupSelection()
		end },
		{ label = "Ungroup", shortcut = "Ctrl+Shift+G", enabled = notRoot, onClick = function()
			store:ungroupSelection()
		end },
		{ label = "Bring to front", shortcut = "Ctrl+]", enabled = notRoot, onClick = function()
			store:bringToFront(node.id)
		end },
		{ label = "Send to back", shortcut = "Ctrl+[", enabled = notRoot, onClick = function()
			store:sendToBack(node.id)
		end },
		{ divider = true },
		{ label = node.locked and "Unlock" or "Lock", enabled = notRoot, onClick = function()
			store:setLocked(node.id, not node.locked)
		end },
		{ label = (node.props.Visible == false) and "Show" or "Hide", enabled = notRoot, onClick = function()
			store:toggleVisible(node.id)
		end },
		{ divider = true },
		{ label = "Delete", shortcut = "Del", danger = true, enabled = notRoot, onClick = function()
			store:deleteSelection()
		end },
	}
	Widgets.contextMenu(items, absX, absY)
end

function LayersPanel:rebuild()
	self._viewSig = self:_viewSignature()
	-- Preserve the scroll offset across the destroy/rebuild so expanding a node (or
	-- any document edit) doesn't fling the tree back to the top. CanvasPosition clamps
	-- itself to the new canvas bounds; the defer waits for AutomaticCanvasSize to settle.
	local savedScroll = self.scroller.CanvasPosition
	task.defer(function()
		if self.scroller and self.scroller.Parent then
			self.scroller.CanvasPosition = savedScroll
		end
	end)

	for _, child in ipairs(self.scroller:GetChildren()) do
		if child:IsA("GuiButton") then
			child:Destroy()
		end
	end
	table.clear(self.rows)
	table.clear(self.nameLabels)
	table.clear(self._ordered)

	local store = self.store
	local filter = (self.filter or ""):lower()
	local order = 0
	-- Width rows are laid out at (the widest row's content, so the whole tree scrolls
	-- horizontally as one block); _maxRowW accumulates it as rows are built.
	self._panelW = math.max(160, self.container.AbsoluteSize.X)
	self._maxRowW = self._panelW

	if filter ~= "" then
		-- Filtered view: show every node whose name matches, plus its ancestors for
		-- context. Collapse state is ignored while searching.
		local show = {}
		Document.walk(store.document, function(node)
			if Document.isModifier(node) and not store.showModifiers then
				return false
			end
			if string.find(node.name:lower(), filter, 1, true) then
				show[node.id] = true
				for _, anc in ipairs(Document.ancestorsOf(store.document, node.id)) do
					show[anc.id] = true
				end
			end
			return true
		end)
		Document.walk(store.document, function(node, parent, depth)
			if Document.isModifier(node) and not store.showModifiers then
				return true
			end
			if show[node.id] then
				order += 1
				self:_buildRow(node, depth, order, node == store.document)
				table.insert(self._ordered, { node = node, parent = parent, depth = depth })
			end
			return true
		end)
	else
		Document.walk(store.document, function(node, parent, depth)
			if Document.isModifier(node) and not store.showModifiers then
				return true
			end
			order += 1
			self:_buildRow(node, depth, order, node == store.document)
			table.insert(self._ordered, { node = node, parent = parent, depth = depth })
			if not store:isExpanded(node.id) then
				return false
			end
			return true
		end)
	end

	-- Give every row the same width (the widest), so selection/hover backgrounds fill
	-- the full horizontally-scrollable canvas instead of stopping at the panel edge.
	local w = self._maxRowW
	for _, row in pairs(self.rows) do
		row.Size = UDim2.new(0, w, 0, Theme.metrics.rowH)
	end
end

function LayersPanel:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
end

return LayersPanel
