-- CursorHint: a small badge that follows the pointer to act as a context cursor
-- (resize arrows over handles, scrub arrows over number inputs, ...).
--
-- Studio gives plugin widgets no real OS-cursor API (PluginMouse needs
-- Plugin:Activate, which steals the ribbon tools), so this draws its own hint
-- on a top-level layer instead. App owns the layer and re-registers it on theme
-- rebuilds; interactive elements opt in via CursorHint.bind.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Icons = require(FigBlox.UI.Icons)
local Drag = require(FigBlox.UI.Drag)

local CursorHint = {}

local layer: Frame? = nil
local hint: Frame? = nil
local currentKind: string? = nil
local sticky: GuiObject? = nil -- the element a drag started from (keep hint alive)
local dragConns: { RBXScriptConnection } = {}

-- kind -> icon builder. "resize"/"scrub" share the double arrow; rotation aims it.
local ICON_FOR: { [string]: (Color3) -> Frame } = {
	resize = Icons.resizeArrow,
	scrub = Icons.resizeArrow,
	rotate = Icons.rotate,
}

function CursorHint.setLayer(frame: Frame)
	layer = frame
	hint = nil -- rebuilt lazily (the old one died with the old layer)
	currentKind = nil
	sticky = nil
end

-- Wire the layer Drag shows during pointer captures, so the hint keeps tracking
-- the pointer mid-drag (the source element stops getting MouseMoved then).
function CursorHint.setDragLayer(dragLayer: Frame)
	for _, c in ipairs(dragConns) do
		c:Disconnect()
	end
	table.clear(dragConns)
	table.insert(dragConns, dragLayer.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement and sticky then
			CursorHint.move(input.Position.X, input.Position.Y)
		end
	end))
	table.insert(dragConns, dragLayer:GetPropertyChangedSignal("Visible"):Connect(function()
		if not dragLayer.Visible and sticky then
			sticky = nil
			CursorHint.hide()
		end
	end))
end

function CursorHint.show(kind: string, rotation: number?)
	if not layer or not ICON_FOR[kind] then
		return
	end
	if not hint or hint.Parent ~= layer or currentKind ~= kind then
		if hint then
			hint:Destroy()
		end
		local pal = Theme.palette()
		hint = Create("Frame", {
			Name = "CursorHint",
			BackgroundColor3 = pal.panelBg,
			BackgroundTransparency = 0.15,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(18, 18),
			Visible = false,
			ZIndex = 390,
			Parent = layer,
			Children = {
				Create("UICorner", { CornerRadius = UDim.new(1, 0) }),
				Create("UIStroke", { Color = pal.border, Thickness = 1 }),
			},
		})
		local icon = ICON_FOR[kind](pal.text)
		icon.Name = "Icon"
		icon.ZIndex = 391
		icon.Parent = hint
		currentKind = kind
	end
	local icon = hint and hint:FindFirstChild("Icon")
	if icon and icon:IsA("GuiObject") then
		icon.Rotation = rotation or 0
	end
end

-- x/y are widget-space absolute coordinates (what MouseMoved / InputObject give).
function CursorHint.move(x: number, y: number)
	if hint and layer then
		local rel = Vector2.new(x, y) - layer.AbsolutePosition
		-- Offset below-right so the hint doesn't sit under the OS cursor itself.
		hint.Position = UDim2.fromOffset(rel.X + 14, rel.Y + 16)
		hint.Visible = true
	end
end

function CursorHint.hide()
	if hint then
		hint.Visible = false
	end
end

-- Make hovering `obj` show a context cursor. `rotation` aims directional icons.
function CursorHint.bind(obj: GuiObject, kind: string, rotation: number?)
	obj.MouseEnter:Connect(function(x, y)
		CursorHint.show(kind, rotation)
		CursorHint.move(x, y)
	end)
	obj.MouseMoved:Connect(function(x, y)
		CursorHint.move(x, y)
	end)
	obj.MouseLeave:Connect(function()
		-- Keep the hint while a drag that started on this element is running.
		if Drag.isActive() and sticky == obj then
			return
		end
		CursorHint.hide()
	end)
	obj.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			sticky = obj
		end
	end)
end

return CursorHint
