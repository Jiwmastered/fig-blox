-- Keys: modifier/key state that works inside a PluginGui.
--
-- UserInputService:IsKeyDown only reflects input while the 3D viewport is
-- focused, so it reads false for keys typed into a dock widget (see Drag.luau
-- for the same problem with mouse-ups). Instead, App feeds every keyboard
-- InputBegan/InputEnded it receives on the widget's surfaces into this module,
-- and everyone reads the live state from here. IsKeyDown is still OR-ed in as
-- a fallback for the cases where Studio does deliver it.
--
-- State is cleared on window blur (a key released while the widget is
-- unfocused would otherwise stick).

local UserInputService = game:GetService("UserInputService")

local Keys = {}

local down: { [Enum.KeyCode]: boolean } = {}

-- Feed from any GuiObject InputBegan. Safe to call with non-keyboard inputs.
function Keys.press(input: InputObject)
	if input.UserInputType == Enum.UserInputType.Keyboard then
		down[input.KeyCode] = true
	end
end

-- Feed from the matching InputEnded.
function Keys.release(input: InputObject)
	if input.UserInputType == Enum.UserInputType.Keyboard then
		down[input.KeyCode] = nil
	end
end

-- Call on window blur so keys released outside the widget don't stick.
function Keys.clear()
	table.clear(down)
end

function Keys.isDown(key: Enum.KeyCode): boolean
	return down[key] == true or UserInputService:IsKeyDown(key)
end

local function anyDown(...): boolean
	for _, k in ipairs({ ... }) do
		if Keys.isDown(k) then
			return true
		end
	end
	return false
end

function Keys.ctrl(): boolean
	return anyDown(Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl, Enum.KeyCode.LeftMeta, Enum.KeyCode.RightMeta)
end

function Keys.shift(): boolean
	return anyDown(Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift)
end

function Keys.alt(): boolean
	return anyDown(Enum.KeyCode.LeftAlt, Enum.KeyCode.RightAlt)
end

function Keys.space(): boolean
	return Keys.isDown(Enum.KeyCode.Space)
end

-- Backstop: when the viewport *is* focused UserInputService works; mirroring it
-- here keeps the table honest either way (all calls are idempotent).
UserInputService.InputBegan:Connect(Keys.press)
UserInputService.InputEnded:Connect(Keys.release)

return Keys
