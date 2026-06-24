-- Drag: a full-window capture layer for pointer drags.
--
-- Inside a PluginGui, InputObject.Position is in widget-space, matching
-- GuiObject.AbsolutePosition. UserInputService:GetMouseLocation() is NOT (it is
-- absolute screen space), so dragging is tracked through a transparent top-level
-- frame that is shown only while a drag is active and captures all movement /
-- button-up events across the whole widget.

local Drag = {}

local layer: Frame? = nil
local active = false

-- Called once by App with a full-size, top-most, normally-hidden Frame.
function Drag.setLayer(frame: Frame)
	layer = frame
	frame.Visible = false
	frame.Active = true
end

function Drag.isActive(): boolean
	return active
end

-- Begin a drag. onMove(widgetPos: Vector2), onEnd() optional.
-- Returns true if the drag started.
function Drag.begin(onMove: (Vector2) -> (), onEnd: (() -> ())?): boolean
	if not layer or active then
		return false
	end
	active = true
	layer.Visible = true

	local moveConn, endConn
	local function finish()
		if moveConn then
			moveConn:Disconnect()
		end
		if endConn then
			endConn:Disconnect()
		end
		if layer then
			layer.Visible = false
		end
		active = false
		if onEnd then
			onEnd()
		end
	end

	moveConn = layer.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			onMove(Vector2.new(input.Position.X, input.Position.Y))
		end
	end)

	endConn = layer.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.MouseButton2
			or input.UserInputType == Enum.UserInputType.MouseButton3
		then
			finish()
		end
	end)

	return true
end

return Drag
