-- ColorPicker: an HSV popup (saturation/value square + hue bar + hex field).
--
-- ColorPicker.open(trigger, color, {
--   onBegin = function() end,            -- once per drag/commit (host records undo)
--   onChange = function(color) end,      -- live updates
-- })

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Util = require(FigBlox.Core.Util)

local ColorPicker = {}

local HUE_KEYPOINTS = ColorSequence.new({
	ColorSequenceKeypoint.new(0.0, Color3.fromRGB(255, 0, 0)),
	ColorSequenceKeypoint.new(1 / 6, Color3.fromRGB(255, 255, 0)),
	ColorSequenceKeypoint.new(2 / 6, Color3.fromRGB(0, 255, 0)),
	ColorSequenceKeypoint.new(3 / 6, Color3.fromRGB(0, 255, 255)),
	ColorSequenceKeypoint.new(4 / 6, Color3.fromRGB(0, 0, 255)),
	ColorSequenceKeypoint.new(5 / 6, Color3.fromRGB(255, 0, 255)),
	ColorSequenceKeypoint.new(1.0, Color3.fromRGB(255, 0, 0)),
})

function ColorPicker.open(trigger: GuiObject, color: Color3, opts)
	opts = opts or {}
	local pal = Theme.palette()
	local h, s, v = color:ToHSV()

	local emitChange, hexCtrl, svCursor, hueCursor, preview, svArea

	local function currentColor()
		return Color3.fromHSV(h, s, v)
	end

	local function refreshVisuals()
		local col = currentColor()
		if svArea then
			svArea.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
		end
		if svCursor then
			svCursor.Position = UDim2.fromScale(s, 1 - v)
		end
		if hueCursor then
			hueCursor.Position = UDim2.fromScale(h, 0.5)
		end
		if preview then
			preview.BackgroundColor3 = col
		end
		if hexCtrl then
			hexCtrl.set(Util.colorToHex(col))
		end
	end

	emitChange = function()
		refreshVisuals()
		if opts.onChange then
			opts.onChange(currentColor())
		end
	end

	Widgets.popup(trigger, 220, 226, function(panel)
		Create("UIPadding", {
			PaddingTop = UDim.new(0, 10),
			PaddingBottom = UDim.new(0, 10),
			PaddingLeft = UDim.new(0, 10),
			PaddingRight = UDim.new(0, 10),
			Parent = panel,
		})
		Create("UIListLayout", {
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 8),
			Parent = panel,
		})

		-- Saturation / Value square ------------------------------------
		svArea = Create("Frame", {
			Name = "SV",
			BackgroundColor3 = Color3.fromHSV(h, 1, 1),
			BorderSizePixel = 0,
			Active = true, -- sink clicks so the popup backdrop doesn't close on drag
			Size = UDim2.new(1, 0, 0, 120),
			LayoutOrder = 1,
			ZIndex = 502,
			Parent = panel,
			Children = { Widgets.corner(4) },
		})
		-- white gradient (saturation, left = white)
		Create("Frame", {
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 503,
			Parent = svArea,
			Children = {
				Widgets.corner(4),
				Create("UIGradient", {
					Color = ColorSequence.new(Color3.new(1, 1, 1)),
					Transparency = NumberSequence.new({
						NumberSequenceKeypoint.new(0, 0),
						NumberSequenceKeypoint.new(1, 1),
					}),
					Rotation = 0,
				}),
			},
		})
		-- black gradient (value, bottom = black)
		Create("Frame", {
			BackgroundColor3 = Color3.new(0, 0, 0),
			BorderSizePixel = 0,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 504,
			Parent = svArea,
			Children = {
				Widgets.corner(4),
				Create("UIGradient", {
					Color = ColorSequence.new(Color3.new(0, 0, 0)),
					Transparency = NumberSequence.new({
						NumberSequenceKeypoint.new(0, 1),
						NumberSequenceKeypoint.new(1, 0),
					}),
					Rotation = 90,
				}),
			},
		})
		svCursor = Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(s, 1 - v),
			Size = UDim2.fromOffset(10, 10),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			ZIndex = 506,
			Parent = svArea,
			Children = { Widgets.corner(5), Widgets.stroke(Color3.new(0, 0, 0), 1) },
		})

		local function svFromPos(pos: Vector2)
			s = Util.clamp((pos.X - svArea.AbsolutePosition.X) / math.max(1, svArea.AbsoluteSize.X), 0, 1)
			v = 1 - Util.clamp((pos.Y - svArea.AbsolutePosition.Y) / math.max(1, svArea.AbsoluteSize.Y), 0, 1)
			emitChange()
		end
		svArea.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				if opts.onBegin then
					opts.onBegin()
				end
				svFromPos(Vector2.new(input.Position.X, input.Position.Y))
				Drag.begin(input, svFromPos)
			end
		end)

		-- Hue bar ------------------------------------------------------
		local hueBar = Create("Frame", {
			Name = "Hue",
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			Active = true, -- sink clicks so the popup backdrop doesn't close on drag
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = 2,
			ZIndex = 502,
			Parent = panel,
			Children = {
				Widgets.corner(4),
				Create("UIGradient", { Color = HUE_KEYPOINTS, Rotation = 0 }),
			},
		})
		hueCursor = Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(h, 0.5),
			Size = UDim2.fromOffset(6, 18),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			ZIndex = 505,
			Parent = hueBar,
			Children = { Widgets.corner(3), Widgets.stroke(Color3.new(0, 0, 0), 1) },
		})
		local function hueFromPos(pos: Vector2)
			h = Util.clamp((pos.X - hueBar.AbsolutePosition.X) / math.max(1, hueBar.AbsoluteSize.X), 0, 1)
			emitChange()
		end
		hueBar.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				if opts.onBegin then
					opts.onBegin()
				end
				hueFromPos(Vector2.new(input.Position.X, input.Position.Y))
				Drag.begin(input, hueFromPos)
			end
		end)

		-- Preview + hex ------------------------------------------------
		local bottom = Create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, Theme.metrics.fieldH),
			LayoutOrder = 3,
			Parent = panel,
		})
		preview = Create("Frame", {
			BackgroundColor3 = currentColor(),
			BorderSizePixel = 0,
			Size = UDim2.fromOffset(Theme.metrics.fieldH, Theme.metrics.fieldH),
			ZIndex = 502,
			Parent = bottom,
			Children = { Widgets.corner(4), Widgets.stroke(pal.border, 1) },
		})
		local _, ctrl = Widgets.textInput({
			text = Util.colorToHex(currentColor()),
			placeholder = "FFFFFF",
			size = UDim2.new(1, -(Theme.metrics.fieldH + 6), 1, 0),
			onFocus = function()
				if opts.onBegin then
					opts.onBegin()
				end
			end,
			onCommit = function(text)
				local col = Util.hexToColor(text)
				if col then
					h, s, v = col:ToHSV()
					emitChange()
				end
			end,
		})
		ctrl.box.Position = UDim2.fromOffset(Theme.metrics.fieldH + 6, 0)
		ctrl.box.ZIndex = 502
		ctrl.box.Parent = bottom
		hexCtrl = ctrl
	end)
end

return ColorPicker
