-- Preview: a Framer-style device preview that lives ON the canvas as another
-- element beside the artboard. The device frame is parented into the canvas
-- `world`, so it pans and zooms with everything else (the world's UIScale is the
-- canvas zoom — the device is not separately scaled). A small screen-fixed control
-- pill (device picker, orientation, close) floats in the viewport.
--
-- It's VIEW-ONLY: it reuses the editor Renderer (which makes instances inert) and
-- adds no selection/drag handlers. Because FigBlox content is scale-based,
-- rendering at each device size shows how the layout reflows. It subscribes to
-- store "document" changes so edits (panels, undo/redo…) update it live.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Icons = require(FigBlox.UI.Icons)
local Renderer = require(FigBlox.Editor.Renderer)

local Preview = {}
Preview.__index = Preview

-- Gap (in canvas/world pixels) between the artboard's right edge and the device.
local GAP = 96

-- Device presets in their natural orientation (phones/tablets portrait, desktops
-- landscape). The orientation toggle swaps width/height. `kind` picks the chrome.
local DEVICES = {
	{ name = "iPhone 15", w = 393, h = 852, kind = "phone" },
	{ name = "iPhone SE", w = 375, h = 667, kind = "phone" },
	{ name = "Pixel 8", w = 412, h = 915, kind = "phone" },
	{ name = "iPad mini", w = 744, h = 1133, kind = "tablet" },
	{ name = 'iPad Pro 11"', w = 834, h = 1194, kind = "tablet" },
	{ name = "Desktop", w = 1280, h = 800, kind = "desktop" },
	{ name = "Desktop HD", w = 1440, h = 900, kind = "desktop" },
	{ name = "Full HD", w = 1920, h = 1080, kind = "desktop" },
}

-- `canvas` is the Canvas instance (gives us world + viewport + view helpers).
function Preview.new(canvas, store, onClose: () -> ())
	local self = setmetatable({
		canvas = canvas,
		store = store,
		onClose = onClose,
		world = canvas.world,
		viewport = canvas.viewport,
		deviceIndex = 1,
		rotated = false,
	}, Preview)

	self:_buildControls(Theme.palette())
	self:_buildDevice()

	self._sub = store:subscribe(function(tag)
		if tag == "document" and self.renderer then
			self.renderer:render(self.store.document)
		end
	end)

	return self
end

-- A compact screen-fixed control pill at the top-center of the viewport: device
-- picker, orientation toggle, live resolution readout, and a close button.
function Preview:_buildControls(pal)
	local pill = Create("Frame", {
		Name = "PreviewControls",
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 12),
		Size = UDim2.fromOffset(360, 30),
		ZIndex = 40,
		Parent = self.viewport,
		Children = {
			Widgets.corner(8),
			Widgets.stroke(pal.border, 1),
			Create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				SortOrder = Enum.SortOrder.LayoutOrder,
				Padding = UDim.new(0, 6),
			}),
			Widgets.padding({ left = 6, right = 6, top = 3, bottom = 3 }),
		},
	})
	self.pill = pill

	local options = {}
	for i, d in ipairs(DEVICES) do
		table.insert(options, { text = d.name, value = i })
	end
	Widgets.dropdown({
		options = options,
		value = self.deviceIndex,
		size = UDim2.fromOffset(150, 24),
		parent = pill,
		layoutOrder = 1,
		onChange = function(index)
			self.deviceIndex = index
			self:_buildDevice()
			self:focus()
		end,
	})
	Widgets.iconButton({
		icon = Icons.rotate,
		parent = pill,
		layoutOrder = 2,
		size = 24,
		onClick = function()
			self.rotated = not self.rotated
			self:_buildDevice()
			self:focus()
		end,
	})
	self.info = Create("TextLabel", {
		Text = "",
		BackgroundTransparency = 1,
		FontFace = Theme.font.regular,
		TextSize = 12,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.fromOffset(96, 24),
		LayoutOrder = 3,
		ZIndex = 41,
		Parent = pill,
	})

	local closeBtn = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.button,
		Size = UDim2.fromOffset(24, 24),
		LayoutOrder = 4,
		ZIndex = 41,
		Parent = pill,
		Children = { Widgets.corner(5) },
	})
	for _, rot in ipairs({ 45, -45 }) do -- drawn X (no font glyphs)
		Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.new(0.5, 0, 0, 1.6),
			BackgroundColor3 = pal.subText,
			BorderSizePixel = 0,
			Rotation = rot,
			ZIndex = 42,
			Parent = closeBtn,
		})
	end
	closeBtn.MouseEnter:Connect(function()
		closeBtn.BackgroundColor3 = pal.buttonHover
	end)
	closeBtn.MouseLeave:Connect(function()
		closeBtn.BackgroundColor3 = pal.button
	end)
	closeBtn.Activated:Connect(function()
		if self.onClose then
			self.onClose()
		end
	end)
end

-- Current device dimensions with the orientation toggle applied.
function Preview:_dims(): (number, number, string)
	local d = DEVICES[self.deviceIndex]
	local w, h = d.w, d.h
	if self.rotated then
		w, h = h, w
	end
	return w, h, d.kind
end

-- Where the device sits in world space: just right of the artboard, top-aligned.
function Preview:_origin(): (number, number)
	local cs = self.store:getCanvasSize()
	return cs.X + GAP, 0
end

-- (Re)build the device frame + its rendered screen in the canvas world. Called on
-- open and whenever the device or orientation changes.
function Preview:_buildDevice()
	if self.wrap then
		self.wrap:Destroy()
	end
	self.renderer = nil

	local pal = Theme.palette()
	local w, h, kind = self:_dims()

	local bezelPad = (kind == "desktop") and 0 or (kind == "tablet" and 16 or 12)
	local topChrome = (kind == "desktop") and 30 or 0
	local screenCorner = (kind == "desktop") and 0 or (kind == "tablet" and 16 or 30)
	local outerCorner = (kind == "desktop") and 10 or (bezelPad + screenCorner)

	self.wrapW = w + bezelPad * 2
	self.wrapH = h + bezelPad * 2 + topChrome

	local ox, oy = self:_origin()
	-- Parented into the world, so pan/zoom (world position + UIScale) move it with
	-- the artboard. Sized in world pixels; the world's zoom scales it on screen.
	self.wrap = Create("Frame", {
		Name = "DevicePreview",
		BackgroundColor3 = (kind == "desktop") and pal.panelBg or Color3.fromRGB(18, 18, 20),
		BorderSizePixel = 0,
		ClipsDescendants = true, -- keep square screen corners inside the rounded frame
		Position = UDim2.fromOffset(ox, oy),
		Size = UDim2.fromOffset(self.wrapW, self.wrapH),
		ZIndex = 2, -- above the artboard (1) within the world
		Parent = self.world,
		Children = {
			Widgets.corner(outerCorner),
			Widgets.stroke((kind == "desktop") and pal.border or Color3.fromRGB(38, 38, 42), (kind == "desktop") and 1 or 2),
		},
	})

	-- A device name tag above the frame (like a Figma frame title), in world pixels.
	Create("TextLabel", {
		Name = "Title",
		Text = DEVICES[self.deviceIndex].name .. (self.rotated and "  (landscape)" or ""),
		BackgroundTransparency = 1,
		FontFace = Theme.font.medium,
		TextSize = 16,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 2, 0, -6),
		Size = UDim2.fromOffset(self.wrapW, 20),
		Parent = self.wrap,
	})

	-- A rounded inner ring reads as a physical device edge (mobile only).
	if kind ~= "desktop" then
		Create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 2,
			Parent = self.wrap,
			Children = { Widgets.corner(outerCorner), Widgets.stroke(Color3.fromRGB(60, 60, 66), 1) },
		})
	end

	-- Desktop browser chrome: a title bar with traffic-light dots + an address pill.
	if kind == "desktop" then
		local titleBar = Create("Frame", {
			BackgroundColor3 = pal.headerBg,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, topChrome),
			ZIndex = 3,
			Parent = self.wrap,
			Children = { Widgets.corner(outerCorner) },
		})
		Create("Frame", { -- square off the bottom corners of the rounded title bar
			BackgroundColor3 = pal.headerBg,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.fromScale(0, 1),
			Size = UDim2.new(1, 0, 0, topChrome / 2),
			ZIndex = 3,
			Parent = titleBar,
		})
		for i, col in ipairs({ Color3.fromRGB(237, 106, 94), Color3.fromRGB(245, 191, 79), Color3.fromRGB(97, 197, 84) }) do
			Create("Frame", {
				BackgroundColor3 = col,
				BorderSizePixel = 0,
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.new(0, 12 + (i - 1) * 16, 0.5, 0),
				Size = UDim2.fromOffset(10, 10),
				ZIndex = 4,
				Parent = titleBar,
				Children = { Widgets.corner(999) },
			})
		end
		Create("Frame", {
			BackgroundColor3 = pal.inputBg,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0.5, 0, 0.5, 0),
			Size = UDim2.new(0.5, 0, 0, topChrome - 12),
			ZIndex = 4,
			Parent = titleBar,
			Children = { Widgets.corner(6) },
		})
	end

	local holder = Create("Frame", {
		Name = "Screen",
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Position = UDim2.fromOffset(bezelPad, bezelPad + topChrome),
		Size = UDim2.fromOffset(w, h),
		ZIndex = 3,
		Parent = self.wrap,
		Children = (screenCorner > 0) and { Widgets.corner(screenCorner) } or nil,
	})

	-- The Renderer forces its artboard to fill its parent, so the artboard fills the
	-- pixel-sized holder = the device resolution. Scale-based children resolve against
	-- that, which is exactly the responsive behavior we want to preview.
	local artboard = Create("Frame", {
		Name = "Artboard",
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 3,
		Parent = holder,
	})
	self.renderer = Renderer.new(artboard)
	self.renderer:render(self.store.document)

	-- Mobile flourishes: a notch pill and a home indicator, drawn over the screen.
	if kind == "phone" then
		Create("Frame", {
			BackgroundColor3 = Color3.fromRGB(12, 12, 14),
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, bezelPad + 8),
			Size = UDim2.fromOffset(math.min(140, w * 0.34), 26),
			ZIndex = 5,
			Parent = self.wrap,
			Children = { Widgets.corner(999) },
		})
	end
	if kind ~= "desktop" then
		Create("Frame", {
			BackgroundColor3 = Color3.fromRGB(220, 220, 224),
			BackgroundTransparency = 0.2,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -(bezelPad + 8)),
			Size = UDim2.fromOffset(w * 0.36, 5),
			ZIndex = 5,
			Parent = self.wrap,
			Children = { Widgets.corner(999) },
		})
	end

	if self.info then
		self.info.Text = string.format("%d × %d", w, h)
	end
end

-- Keep the device pinned to the artboard's right edge when the canvas resizes.
-- (Pan/zoom itself needs no work — the world moves the device for us.)
function Preview:reposition()
	if self.wrap then
		local ox, oy = self:_origin()
		self.wrap.Position = UDim2.fromOffset(ox, oy)
	end
end

-- Pan/zoom the canvas so the device is framed in the viewport.
function Preview:focus()
	if not self.wrapW then
		return
	end
	local ox, oy = self:_origin()
	self.canvas:focusWorldRect(ox, oy - 24, self.wrapW, self.wrapH + 24)
end

function Preview:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
	if self.wrap then
		self.wrap:Destroy()
	end
	if self.pill then
		self.pill:Destroy()
	end
end

return Preview
