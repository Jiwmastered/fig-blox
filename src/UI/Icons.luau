-- Icons: crisp line icons drawn from primitive Frames (no font glyphs, no
-- external assets) so they are always visible in any theme/font. Each builder
-- takes a color and returns an unparented square host frame; primitives are
-- positioned in a normalized 0..1 box and a UIAspectRatioConstraint keeps it
-- square inside non-square buttons.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)

local Icons = {}

local TH = 1.6 -- default stroke/line thickness in px

local function host(): Frame
	local c = Create("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.7, 0.7),
		Children = { Create("UIAspectRatioConstraint", { AspectRatio = 1 }) },
	})
	return c
end

-- filled rect (also used as a line via thin px height)
local function fill(parent, color, x, y, w, h, rot, cornerScale)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(x, y),
		Size = UDim2.fromScale(w, h),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Rotation = rot or 0,
		Parent = parent,
		Children = cornerScale and { Create("UICorner", { CornerRadius = UDim.new(cornerScale, 0) }) } or nil,
	})
end

-- a line of scale length `len`, thickness px `th`, rotated `rot` degrees
local function seg(parent, color, x, y, len, rot, th)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(x, y),
		Size = UDim2.new(len, 0, 0, th or TH),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Rotation = rot or 0,
		Parent = parent,
		Children = { Create("UICorner", { CornerRadius = UDim.new(1, 0) }) },
	})
end

-- outline rect
local function outline(parent, color, x, y, w, h, cornerPx, th)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(x, y),
		Size = UDim2.fromScale(w, h),
		BackgroundTransparency = 1,
		Parent = parent,
		Children = {
			Create("UIStroke", { Color = color, Thickness = th or TH }),
			Create("UICorner", { CornerRadius = UDim.new(0, cornerPx or 2) }),
		},
	})
end

local function ring(parent, color, x, y, d, th)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(x, y),
		Size = UDim2.fromScale(d, d),
		BackgroundTransparency = 1,
		Parent = parent,
		Children = {
			Create("UIStroke", { Color = color, Thickness = th or TH }),
			Create("UICorner", { CornerRadius = UDim.new(1, 0) }),
		},
	})
end

local function dot(parent, color, x, y, d)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(x, y),
		Size = UDim2.fromScale(d, d),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Parent = parent,
		Children = { Create("UICorner", { CornerRadius = UDim.new(1, 0) }) },
	})
end

-- Node / shape icons -----------------------------------------------------

function Icons.screen(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.92, 0.74, 3)
	seg(c, color, 0.5, 0.86, 0.4, 0)
	return c
end

function Icons.frame(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.9, 0.9, 2)
	return c
end

function Icons.ellipse(color)
	local c = host()
	ring(c, color, 0.5, 0.5, 0.92)
	return c
end

function Icons.text(color)
	local c = host()
	seg(c, color, 0.5, 0.2, 0.7, 0) -- top bar
	seg(c, color, 0.5, 0.55, 0.7, 90) -- stem
	return c
end

function Icons.button(color)
	local c = host()
	fill(c, color, 0.5, 0.5, 0.9, 0.56, 0, 0.28)
	return c
end

function Icons.input(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.92, 0.56, 2)
	seg(c, color, 0.32, 0.5, 0.28, 90)
	return c
end

function Icons.image(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.9, 0.9, 2)
	dot(c, color, 0.34, 0.34, 0.16)
	seg(c, color, 0.55, 0.66, 0.5, -32) -- "mountain"
	seg(c, color, 0.35, 0.7, 0.3, 32)
	return c
end

function Icons.scroll(color)
	local c = host()
	outline(c, color, 0.46, 0.5, 0.82, 0.9, 2)
	seg(c, color, 0.42, 0.36, 0.5, 0)
	seg(c, color, 0.42, 0.5, 0.5, 0)
	seg(c, color, 0.42, 0.64, 0.5, 0)
	fill(c, color, 0.9, 0.5, 0.06, 0.5, 0, 1) -- scrollbar
	return c
end

-- Modifier icons ---------------------------------------------------------

function Icons.corner(color)
	local c = host()
	-- a top-left bracket, reading as "rounded corner"
	seg(c, color, 0.52, 0.26, 0.56, 0)
	seg(c, color, 0.26, 0.52, 0.56, 90)
	return c
end

function Icons.stroke(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.86, 0.86, 2, 2.6)
	return c
end

function Icons.gradient(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.9, 0.9, 2)
	dot(c, color, 0.36, 0.64, 0.18)
	dot(c, color, 0.6, 0.4, 0.12)
	return c
end

function Icons.list(color)
	local c = host()
	seg(c, color, 0.5, 0.28, 0.78, 0, 2.4)
	seg(c, color, 0.5, 0.5, 0.78, 0, 2.4)
	seg(c, color, 0.5, 0.72, 0.78, 0, 2.4)
	return c
end

function Icons.grid(color)
	local c = host()
	outline(c, color, 0.32, 0.32, 0.36, 0.36, 1)
	outline(c, color, 0.68, 0.32, 0.36, 0.36, 1)
	outline(c, color, 0.32, 0.68, 0.36, 0.36, 1)
	outline(c, color, 0.68, 0.68, 0.36, 0.36, 1)
	return c
end

function Icons.padding(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.92, 0.92, 2)
	outline(c, color, 0.5, 0.5, 0.5, 0.5, 1)
	return c
end

function Icons.aspect(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.92, 0.7, 2)
	return c
end

function Icons.flex(color)
	-- a double-headed arrow, reading as "fill / stretch to fit"
	local c = host()
	seg(c, color, 0.5, 0.5, 0.6, 0)
	seg(c, color, 0.26, 0.4, 0.18, 45)
	seg(c, color, 0.26, 0.6, 0.18, -45)
	seg(c, color, 0.74, 0.4, 0.18, -45)
	seg(c, color, 0.74, 0.6, 0.18, 45)
	return c
end

-- Position / constraints / rotation icons --------------------------------

function Icons.angle(color)
	-- an "∟" angle mark for the rotation field
	local c = host()
	seg(c, color, 0.34, 0.52, 0.5, 90)
	seg(c, color, 0.56, 0.74, 0.5, 0)
	seg(c, color, 0.58, 0.42, 0.34, -38)
	return c
end

function Icons.rotate(color)
	local c = host()
	ring(c, color, 0.5, 0.52, 0.62)
	seg(c, color, 0.74, 0.26, 0.16, 20)
	seg(c, color, 0.84, 0.36, 0.16, 100)
	return c
end

function Icons.flipH(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.74, 90) -- center axis
	seg(c, color, 0.28, 0.42, 0.2, 52)
	seg(c, color, 0.28, 0.58, 0.2, -52)
	seg(c, color, 0.72, 0.42, 0.2, -52)
	seg(c, color, 0.72, 0.58, 0.2, 52)
	return c
end

function Icons.flipV(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.74, 0) -- center axis
	seg(c, color, 0.42, 0.28, 0.2, 38)
	seg(c, color, 0.58, 0.28, 0.2, -38)
	seg(c, color, 0.42, 0.72, 0.2, -38)
	seg(c, color, 0.58, 0.72, 0.2, 38)
	return c
end

function Icons.distribute(color)
	local c = host()
	seg(c, color, 0.5, 0.24, 0.82, 0, 2.4)
	seg(c, color, 0.5, 0.5, 0.82, 0, 2.4)
	seg(c, color, 0.5, 0.76, 0.82, 0, 2.4)
	return c
end

function Icons.constrainH(color)
	local c = host()
	seg(c, color, 0.2, 0.5, 0.5, 90, 2)
	seg(c, color, 0.8, 0.5, 0.5, 90, 2)
	seg(c, color, 0.5, 0.5, 0.56, 0)
	return c
end

function Icons.constrainV(color)
	local c = host()
	seg(c, color, 0.5, 0.2, 0.5, 0, 2)
	seg(c, color, 0.5, 0.8, 0.5, 0, 2)
	seg(c, color, 0.5, 0.5, 0.56, 90)
	return c
end

function Icons.absolute(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.78, 0.78, 2)
	dot(c, color, 0.5, 0.5, 0.22)
	return c
end

-- UI icons ---------------------------------------------------------------

function Icons.chevronRight(color)
	local c = host()
	seg(c, color, 0.5, 0.36, 0.34, 45)
	seg(c, color, 0.5, 0.64, 0.34, -45)
	return c
end

function Icons.chevronDown(color)
	local c = host()
	seg(c, color, 0.37, 0.5, 0.34, 45)
	seg(c, color, 0.63, 0.5, 0.34, -45)
	return c
end

function Icons.eye(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.96, 0.56, 999)
	dot(c, color, 0.5, 0.5, 0.26)
	return c
end

function Icons.eyeOff(color)
	local c = Icons.eye(color)
	seg(c, color, 0.5, 0.5, 1.0, 38)
	return c
end

function Icons.lock(color)
	local c = host()
	fill(c, color, 0.5, 0.64, 0.66, 0.46, 0, 0.18)
	ring(c, color, 0.5, 0.36, 0.5)
	return c
end

function Icons.unlock(color)
	local c = host()
	fill(c, color, 0.5, 0.64, 0.66, 0.46, 0, 0.18)
	ring(c, color, 0.72, 0.32, 0.5)
	return c
end

function Icons.modifiers(color)
	local c = host()
	seg(c, color, 0.5, 0.36, 0.78, 0, 2.2)
	dot(c, color, 0.66, 0.36, 0.2)
	seg(c, color, 0.5, 0.64, 0.78, 0, 2.2)
	dot(c, color, 0.36, 0.64, 0.2)
	return c
end

function Icons.check(color)
	local c = host()
	seg(c, color, 0.38, 0.6, 0.3, 45, 2.2)
	seg(c, color, 0.62, 0.46, 0.6, -52, 2.2)
	return c
end

function Icons.undo(color)
	local c = host()
	seg(c, color, 0.52, 0.5, 0.6, 0)
	seg(c, color, 0.28, 0.38, 0.26, 45)
	seg(c, color, 0.28, 0.62, 0.26, -45)
	return c
end

function Icons.redo(color)
	local c = host()
	seg(c, color, 0.48, 0.5, 0.6, 0)
	seg(c, color, 0.72, 0.38, 0.26, -45)
	seg(c, color, 0.72, 0.62, 0.26, 45)
	return c
end

function Icons.duplicate(color)
	local c = host()
	outline(c, color, 0.4, 0.6, 0.5, 0.5, 2)
	outline(c, color, 0.6, 0.4, 0.5, 0.5, 2)
	return c
end

function Icons.group(color)
	local c = host()
	outline(c, color, 0.5, 0.5, 0.84, 0.84, 1)
	dot(c, color, 0.08, 0.08, 0.18)
	dot(c, color, 0.92, 0.08, 0.18)
	dot(c, color, 0.08, 0.92, 0.18)
	dot(c, color, 0.92, 0.92, 0.18)
	return c
end

function Icons.trash(color)
	local c = host()
	seg(c, color, 0.5, 0.26, 0.74, 0) -- lid
	seg(c, color, 0.5, 0.18, 0.3, 0) -- handle
	outline(c, color, 0.5, 0.6, 0.54, 0.6, 2)
	return c
end

-- Arrange icons (z-order) ------------------------------------------------

local function upArrow(c, color, cy)
	seg(c, color, 0.5, cy + 0.08, 0.5, 90)
	seg(c, color, 0.4, cy - 0.06, 0.22, 45)
	seg(c, color, 0.6, cy - 0.06, 0.22, -45)
end

function Icons.arrangeFront(color)
	local c = host()
	seg(c, color, 0.5, 0.16, 0.7, 0)
	upArrow(c, color, 0.58)
	return c
end

function Icons.arrangeBack(color)
	local c = host()
	seg(c, color, 0.5, 0.84, 0.7, 0)
	-- down arrow
	seg(c, color, 0.5, 0.42, 0.5, 90)
	seg(c, color, 0.4, 0.56, 0.22, -45)
	seg(c, color, 0.6, 0.56, 0.22, 45)
	return c
end

function Icons.arrangeUp(color)
	local c = host()
	upArrow(c, color, 0.5)
	return c
end

function Icons.arrangeDown(color)
	local c = host()
	seg(c, color, 0.5, 0.42, 0.5, 90)
	seg(c, color, 0.4, 0.58, 0.22, -45)
	seg(c, color, 0.6, 0.58, 0.22, 45)
	return c
end

-- Align icons ------------------------------------------------------------

function Icons.alignLeft(color)
	local c = host()
	seg(c, color, 0.16, 0.5, 0.8, 90, 2)
	fill(c, color, 0.55, 0.36, 0.6, 0.18)
	fill(c, color, 0.45, 0.64, 0.4, 0.18)
	return c
end

function Icons.alignRight(color)
	local c = host()
	seg(c, color, 0.84, 0.5, 0.8, 90, 2)
	fill(c, color, 0.45, 0.36, 0.6, 0.18)
	fill(c, color, 0.55, 0.64, 0.4, 0.18)
	return c
end

function Icons.alignHCenter(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.8, 90, 2)
	fill(c, color, 0.5, 0.36, 0.7, 0.18)
	fill(c, color, 0.5, 0.64, 0.44, 0.18)
	return c
end

function Icons.alignTop(color)
	local c = host()
	seg(c, color, 0.5, 0.16, 0.8, 0, 2)
	fill(c, color, 0.36, 0.55, 0.18, 0.6)
	fill(c, color, 0.64, 0.45, 0.18, 0.4)
	return c
end

function Icons.alignBottom(color)
	local c = host()
	seg(c, color, 0.5, 0.84, 0.8, 0, 2)
	fill(c, color, 0.36, 0.45, 0.18, 0.6)
	fill(c, color, 0.64, 0.55, 0.18, 0.4)
	return c
end

function Icons.alignVCenter(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.8, 0, 2)
	fill(c, color, 0.36, 0.5, 0.18, 0.7)
	fill(c, color, 0.64, 0.5, 0.18, 0.44)
	return c
end

-- Tool icons -------------------------------------------------------------

function Icons.cursor(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.5, 45) -- shaft (up-left arrow)
	seg(c, color, 0.32, 0.3, 0.26, 0) -- top barb
	seg(c, color, 0.3, 0.32, 0.26, 90) -- side barb
	return c
end

function Icons.hand(color)
	local c = host()
	outline(c, color, 0.5, 0.6, 0.46, 0.5, 4) -- palm
	seg(c, color, 0.38, 0.32, 0.26, 90) -- fingers
	seg(c, color, 0.5, 0.28, 0.32, 90)
	seg(c, color, 0.62, 0.32, 0.26, 90)
	return c
end

function Icons.help(color)
	local c = host()
	ring(c, color, 0.5, 0.5, 0.92) -- enclosing circle
	-- a small "?" : top hook + stem + dot
	seg(c, color, 0.5, 0.3, 0.28, 0) -- top of the hook
	seg(c, color, 0.64, 0.37, 0.16, 90) -- right down-stroke
	seg(c, color, 0.5, 0.47, 0.16, 0) -- inward
	seg(c, color, 0.5, 0.54, 0.1, 90) -- stem
	dot(c, color, 0.5, 0.7, 0.09) -- the dot
	return c
end

-- Double-headed arrow (↔). Rotate the returned frame to point it any direction
-- (resize cursors, number scrubbing).
function Icons.resizeArrow(color)
	local c = host()
	seg(c, color, 0.5, 0.5, 0.9, 0) -- shaft
	seg(c, color, 0.14, 0.42, 0.24, -45) -- left barbs
	seg(c, color, 0.14, 0.58, 0.24, 45)
	seg(c, color, 0.86, 0.42, 0.24, 45) -- right barbs
	seg(c, color, 0.86, 0.58, 0.24, -45)
	return c
end

function Icons.get(name: string)
	return (Icons :: any)[name]
end

return Icons
