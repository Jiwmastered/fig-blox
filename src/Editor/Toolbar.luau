-- Toolbar: the top strip. Left = insert shapes + edit actions; right = view /
-- file actions (Fit, Import, Export, New) wired to callbacks from App.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Icons = require(FigBlox.UI.Icons)
local NodeTypes = require(FigBlox.Core.NodeTypes)

local Toolbar = {}
Toolbar.__index = Toolbar

function Toolbar.new(container: Instance, store, actions)
	local self = setmetatable({ store = store }, Toolbar)
	local pal = Theme.palette()

	local bar = Create("Frame", {
		BackgroundColor3 = pal.headerBg,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = container,
		Children = {
			Create("UIPadding", {
				PaddingLeft = UDim.new(0, 6),
				PaddingRight = UDim.new(0, 6),
				PaddingTop = UDim.new(0, 4),
				PaddingBottom = UDim.new(0, 4),
			}),
		},
	})

	local left = Create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -306, 1, 0),
		Parent = bar,
		Children = { Widgets.hlist(4) },
	})
	local right = Create("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, 300, 1, 0),
		Parent = bar,
		Children = {
			Create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				HorizontalAlignment = Enum.HorizontalAlignment.Right,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				SortOrder = Enum.SortOrder.LayoutOrder,
				Padding = UDim.new(0, 4),
			}),
		},
	})

	local function sep(parent, order)
		Create("Frame", {
			BackgroundColor3 = pal.divider,
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(1, Theme.metrics.headerH - 12),
			LayoutOrder = order,
			Parent = parent,
		})
	end

	local order = 0
	local function ord()
		order += 1
		return order
	end

	-- Tool buttons set the active tool; the canvas switches behavior (Move = select/
	-- drag, a shape tool = draw-to-create, Hand = pan). Active state mirrors store.tool.
	local toolRefreshers = {}
	local function toolButton(icon, tool)
		local _, refresh = Widgets.iconButton({
			icon = icon,
			parent = left,
			layoutOrder = ord(),
			active = store.tool == tool,
			onClick = function()
				store:setTool(tool)
			end,
		})
		toolRefreshers[tool] = refresh
	end

	toolButton(Icons.cursor, "move")
	toolButton(Icons.hand, "hand")
	sep(left, ord())

	-- Shape tools (each value is a NodeTypes kind, armed for draw-to-create).
	for _, kind in ipairs(NodeTypes.insertOrder) do
		local def = NodeTypes.get(kind)
		toolButton(Icons.get(def.icon), kind)
	end

	self._toolSub = store:subscribe(function(tag)
		if tag == "view" then
			for tool, refresh in pairs(toolRefreshers) do
				refresh(store.tool == tool)
			end
		end
	end)

	sep(left, ord())

	-- Edit actions
	local function action(icon, fn)
		Widgets.iconButton({ icon = icon, parent = left, layoutOrder = ord(), onClick = fn })
	end
	action(Icons.undo, function() store:undo() end)
	action(Icons.redo, function() store:redo() end)
	action(Icons.duplicate, function() store:duplicateSelection() end)
	action(Icons.group, function() store:groupSelection() end)
	action(Icons.trash, function() store:deleteSelection() end)

	-- Right actions
	if actions.onHelp then
		Widgets.iconButton({ icon = Icons.help, parent = right, layoutOrder = 0, size = Theme.metrics.fieldH + 2, onClick = actions.onHelp })
	end
	Widgets.button({ text = "Fit", parent = right, layoutOrder = 1, size = UDim2.fromOffset(40, Theme.metrics.fieldH + 2), onClick = actions.onFit })
	Widgets.button({ text = "Import", parent = right, layoutOrder = 2, size = UDim2.fromOffset(56, Theme.metrics.fieldH + 2), onClick = actions.onImport })
	Widgets.button({ text = "New", parent = right, layoutOrder = 3, size = UDim2.fromOffset(42, Theme.metrics.fieldH + 2), onClick = actions.onNew })
	if actions.onPreview then
		Widgets.button({ text = "Preview", parent = right, layoutOrder = 4, size = UDim2.fromOffset(62, Theme.metrics.fieldH + 2), onClick = actions.onPreview })
	end
	Widgets.button({ text = "Export", primary = true, parent = right, layoutOrder = 5, size = UDim2.fromOffset(56, Theme.metrics.fieldH + 2), onClick = actions.onExport })

	return self
end

function Toolbar:destroy()
	if self._toolSub then
		self._toolSub:Disconnect()
	end
end

return Toolbar
