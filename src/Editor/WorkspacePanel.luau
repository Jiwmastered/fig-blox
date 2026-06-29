-- WorkspacePanel: a browser for the GUI containers that already exist in the
-- place — ScreenGui / SurfaceGui / BillboardGui / AdGui under StarterGui, the
-- Workspace and (at runtime) PlayerGui. Clicking one imports it into FigBlox for
-- editing; this is the "see all the ScreenGuis in the workspace" panel.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Icons = require(FigBlox.UI.Icons)

local Selection = game:GetService("Selection")

local GUI_CLASSES = { "ScreenGui", "SurfaceGui", "BillboardGui", "AdGui" }

local WorkspacePanel = {}
WorkspacePanel.__index = WorkspacePanel

-- Roots to scan. PlayerGui only exists during a playtest; pcall keeps edit-time safe.
local function scanRoots(): { Instance }
	local roots = {}
	local function add(name)
		local ok, svc = pcall(function()
			return game:GetService(name)
		end)
		if ok and svc then
			table.insert(roots, svc)
		end
	end
	add("StarterGui")
	add("Workspace")
	add("Players") -- PlayerGui, only populated during a playtest
	return roots
end

local function isGui(inst: Instance): boolean
	for _, cls in ipairs(GUI_CLASSES) do
		if inst:IsA(cls) then
			return true
		end
	end
	return false
end

function WorkspacePanel.new(container: Instance, store, actions)
	local self = setmetatable({ store = store, actions = actions or {} }, WorkspacePanel)
	local pal = Theme.palette()

	local header = Create("Frame", {
		BackgroundColor3 = pal.headerBg,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, Theme.metrics.headerH),
		Parent = container,
		Children = { Widgets.padding({ left = 10, right = 6 }) },
	})
	Create("TextLabel", {
		Text = "IN THIS PLACE",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 12,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -28, 1, 0),
		Parent = header,
	})
	local refresh = Widgets.iconButton({
		icon = Icons.redo,
		flat = true,
		parent = header,
		size = Theme.metrics.headerH - 12,
		onClick = function()
			self:refresh()
		end,
	})
	refresh.AnchorPoint = Vector2.new(1, 0.5)
	refresh.Position = UDim2.new(1, -2, 0.5, 0)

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

	self:refresh()
	return self
end

function WorkspacePanel:_collect(): { Instance }
	local out = {}
	for _, root in ipairs(scanRoots()) do
		-- Top-level GUIs only (don't recurse into a ScreenGui's own descendants).
		local ok, descendants = pcall(function()
			return root:GetDescendants()
		end)
		if ok then
			for _, d in ipairs(descendants) do
				if isGui(d) then
					table.insert(out, d)
				end
			end
		end
	end
	return out
end

function WorkspacePanel:refresh()
	local pal = Theme.palette()
	for _, child in ipairs(self.scroller:GetChildren()) do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end

	local guis = self:_collect()
	if #guis == 0 then
		Create("TextLabel", {
			Text = "No GUIs found.\nCreate a ScreenGui in StarterGui,\nor Export from FigBlox.",
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 12,
			TextColor3 = pal.dimText,
			TextWrapped = true,
			Size = UDim2.new(1, -16, 0, 60),
			Position = UDim2.fromOffset(8, 8),
			Parent = self.scroller,
		})
		return
	end

	for i, gui in ipairs(guis) do
		local row = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = pal.panelBg,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, Theme.metrics.rowH + 6),
			LayoutOrder = i,
			Parent = self.scroller,
			Children = { Widgets.padding({ left = 8, right = 8 }) },
		})
		Create("TextLabel", {
			Text = gui.Name,
			BackgroundTransparency = 1,
			FontFace = Theme.font.medium,
			TextSize = 13,
			TextColor3 = pal.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(0, 2),
			Size = UDim2.new(1, 0, 0, 15),
			Parent = row,
		})
		Create("TextLabel", {
			Text = gui.ClassName .. " · " .. (gui.Parent and gui.Parent.Name or "?"),
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 11,
			TextColor3 = pal.dimText,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(0, 16),
			Size = UDim2.new(1, 0, 0, 13),
			Parent = row,
		})
		row.MouseEnter:Connect(function()
			row.BackgroundTransparency = 0
			row.BackgroundColor3 = pal.itemHover
		end)
		row.MouseLeave:Connect(function()
			row.BackgroundTransparency = 1
		end)
		row.Activated:Connect(function()
			Selection:Set({ gui })
			if self.actions.onImportInstance then
				self.actions.onImportInstance(gui)
			end
		end)
	end
end

function WorkspacePanel:destroy()
	-- Rows are children of the container, torn down with it; nothing else to clean.
end

return WorkspacePanel
