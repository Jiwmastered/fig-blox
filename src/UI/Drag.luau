-- Drag: a full-window capture layer for pointer drags.
--
-- Inside a PluginGui, InputObject.Position is in widget-space, matching
-- GuiObject.AbsolutePosition, so movement is read from a transparent top-level
-- frame shown only while a drag is active.
--
-- The END of the drag is detected from the *originating* InputObject's Changed
-- signal (UserInputState -> End). This is the reliable method inside a plugin
-- widget: a separate GuiObject's InputEnded only fires for inputs that it itself
-- received in InputBegan, and UserInputService often does not see mouse-ups that
-- happen over a PluginGui. Watching the press input directly always fires.

local UserInputService = game:GetService("UserInputService")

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

-- Begin a drag.
--   input  the InputObject from the InputBegan that started the drag (for end detection)
--   onMove(widgetPos: Vector2)
--   onEnd() optional
function Drag.begin(input: InputObject?, onMove: (Vector2) -> (), onEnd: (() -> ())?): boolean
	if not layer or active then
		return false
	end
	active = true
	layer.Visible = true

	local moveConn, endConn, uisConn
	local finished = false
	local function finish()
		if finished then
			return
		end
		finished = true
		if moveConn then
			moveConn:Disconnect()
		end
		if endConn then
			endConn:Disconnect()
		end
		if uisConn then
			uisConn:Disconnect()
		end
		if layer then
			layer.Visible = false
		end
		active = false
		if onEnd then
			onEnd()
		end
	end

	moveConn = layer.InputChanged:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseMovement then
			onMove(Vector2.new(i.Position.X, i.Position.Y))
		end
	end)

	-- Primary, reliable terminator: the press input itself transitioning to End.
	if input then
		endConn = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				finish()
			end
		end)
	end

	-- Backstop for any case the above misses.
	uisConn = UserInputService.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1
			or i.UserInputType == Enum.UserInputType.MouseButton2
			or i.UserInputType == Enum.UserInputType.MouseButton3
		then
			finish()
		end
	end)

	return true
end

return Drag
