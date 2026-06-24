-- LayersPanel: the docked tree browser. Click to select (Shift to multi-select),
-- double-click a name to rename, toggle visibility / lock, expand/collapse, and
-- reveal modifier nodes (UICorner, UIStroke, ...) with the header toggle.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Document = require(FigBlox.Core.Document)
local NodeTypes = require(FigBlox.Core.NodeTypes)

local LayersPanel = {}
LayersPanel.__index = LayersPanel

function LayersPanel.new(container: Instance, store)
	local self = setmetatable({ store = store, rows = {} }, LayersPanel)
	local pal = Theme.palette()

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
	Widgets.iconButton({
		glyph = "❖",
		flat = true,
		active = store.showModifiers,
		parent = header,
		size = Theme.metrics.headerH - 10,
		onClick = function()
			store:setShowModifiers(not store.showModifiers)
		end,
	}).Position = UDim2.new(1, -(Theme.metrics.headerH - 6), 0.5, 0)
	-- anchor the toggle to the right
	for _, child in ipairs(header:GetChildren()) do
		if child:IsA("TextButton") then
			child.AnchorPoint = Vector2.new(1, 0.5)
			child.Position = UDim2.new(1, -2, 0.5, 0)
		end
	end

	self.scroller = Widgets.scroller({
		parent = container,
		size = UDim2.new(1, 0, 1, -Theme.metrics.headerH),
	})
	self.scroller.Position = UDim2.fromOffset(0, Theme.metrics.headerH)
	Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = self.scroller,
	})

	self._viewSig = ""
	self:rebuild()

	self._sub = store:subscribe(function(tag)
		if tag == "document" then
			self:rebuild()
		elseif tag == "selection" then
			self:refreshSelection()
		elseif tag == "view" then
			local sig = self:_viewSignature()
			if sig ~= self._viewSig then
				self:rebuild()
			end
		end
	end)

	return self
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

function LayersPanel:refreshSelection()
	local pal = Theme.palette()
	for id, row in pairs(self.rows) do
		local selected = self.store:isSelected(id)
		row.BackgroundColor3 = selected and pal.selected or pal.panelBg
		row.BackgroundTransparency = selected and 0 or 1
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

	local row = Create("TextButton", {
		Name = node.name,
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = selected and pal.selected or pal.panelBg,
		BackgroundTransparency = selected and 0 or 1,
		Size = UDim2.new(1, 0, 0, Theme.metrics.rowH),
		LayoutOrder = order,
		Parent = self.scroller,
	})
	self.rows[node.id] = row

	row.MouseEnter:Connect(function()
		if not store:isSelected(node.id) then
			row.BackgroundColor3 = pal.itemHover
			row.BackgroundTransparency = 0
		end
	end)
	row.MouseLeave:Connect(function()
		if not store:isSelected(node.id) then
			row.BackgroundColor3 = pal.panelBg
			row.BackgroundTransparency = 1
		end
	end)

	-- expand/collapse arrow
	if self:_hasVisibleChildren(node) then
		local arrow = Create("TextButton", {
			Text = store:isExpanded(node.id) and "▾" or "▸",
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 10,
			TextColor3 = pal.subText,
			Position = UDim2.fromOffset(indent - 12, 0),
			Size = UDim2.fromOffset(14, Theme.metrics.rowH),
			Parent = row,
		})
		arrow.Activated:Connect(function()
			store:toggleExpanded(node.id)
		end)
	end

	-- type icon
	Create("TextLabel", {
		Text = def and def.icon or "▭",
		BackgroundTransparency = 1,
		FontFace = Theme.font.regular,
		TextSize = 13,
		TextColor3 = Document.isModifier(node) and pal.dimText or pal.subText,
		Position = UDim2.fromOffset(indent + 6, 0),
		Size = UDim2.fromOffset(16, Theme.metrics.rowH),
		Parent = row,
	})

	-- name
	local nameLabel = Create("TextLabel", {
		Text = node.name,
		BackgroundTransparency = 1,
		FontFace = isRoot and Theme.font.medium or Theme.font.regular,
		TextSize = 13,
		TextColor3 = hidden and pal.dimText or pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(indent + 26, 0),
		Size = UDim2.new(1, -(indent + 26) - 44, 1, 0),
		Parent = row,
	})

	-- visibility + lock toggles (not on the root)
	if not isRoot then
		local eye = Create("TextButton", {
			Text = hidden and "◌" or "◉",
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 13,
			TextColor3 = hidden and pal.dimText or pal.subText,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -24, 0, 0),
			Size = UDim2.fromOffset(20, Theme.metrics.rowH),
			Parent = row,
		})
		eye.Activated:Connect(function()
			store:toggleVisible(node.id)
		end)

		local lock = Create("TextButton", {
			Text = node.locked and "🔒" or "🔓",
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 12,
			TextColor3 = node.locked and pal.text or pal.dimText,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -4, 0, 0),
			Size = UDim2.fromOffset(20, Theme.metrics.rowH),
			Parent = row,
		})
		lock.Activated:Connect(function()
			store:setLocked(node.id, not node.locked)
		end)
	end

	-- selection + double-click rename
	local lastClick = 0
	row.Activated:Connect(function()
		local now = os.clock()
		if now - lastClick < 0.32 and store:isSelected(node.id) then
			self:_startRename(node, nameLabel)
		else
			local UserInputService = game:GetService("UserInputService")
			if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift) then
				store:toggleSelection(node.id)
			else
				store:selectOnly(node.id)
			end
		end
		lastClick = now
	end)
end

function LayersPanel:rebuild()
	self._viewSig = self:_viewSignature()
	for _, child in ipairs(self.scroller:GetChildren()) do
		if child:IsA("GuiButton") then
			child:Destroy()
		end
	end
	table.clear(self.rows)

	local store = self.store
	local order = 0
	Document.walk(store.document, function(node, parent, depth)
		if Document.isModifier(node) and not store.showModifiers then
			return true
		end
		order += 1
		self:_buildRow(node, depth, order, node == store.document)
		if not store:isExpanded(node.id) then
			return false
		end
		return true
	end)
end

function LayersPanel:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
end

return LayersPanel
