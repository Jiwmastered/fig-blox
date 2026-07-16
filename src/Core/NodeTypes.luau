-- NodeTypes: the registry of node "kinds".
--
-- A kind maps a friendly editor concept to a Roblox ClassName, a set of default
-- properties (real datatypes), an icon glyph for the Layers panel, and flags.
-- Designed content defaults to Scale-based UDim2 so layouts are responsive.

local NodeTypes = {}

-- Modifier kinds are non-GuiObject children (UICorner, UIStroke, ...). They are
-- modelled as ordinary nodes so the tree round-trips losslessly, but the editor
-- treats them specially (hidden in Layers by default, surfaced as inspector rows).
local MODIFIER_CLASSES = {
	UICorner = true,
	UIStroke = true,
	UIGradient = true,
	UIListLayout = true,
	UIGridLayout = true,
	UIPadding = true,
	UIAspectRatioConstraint = true,
	UISizeConstraint = true,
	UITextSizeConstraint = true,
	UIFlexItem = true,
}

-- Offset-primary defaults: the editor's coordinate system is pixels (Offset), with
-- AnchorPoint (0,0) and Scale 0. Scale is introduced ONLY by responsive constraints
-- (Right/Center use Position.Scale, Scale/Stretch use Size.Scale) — see Store:setConstraint.
local function commonGuiDefaults(): { [string]: any }
	return {
		Size = UDim2.fromOffset(160, 100),
		Position = UDim2.fromOffset(40, 40),
		AnchorPoint = Vector2.new(0, 0),
		Rotation = 0,
		BackgroundColor3 = Color3.fromRGB(225, 228, 232),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		Visible = true,
		ClipsDescendants = false,
	}
end

local function textDefaults(): { [string]: any }
	local t = commonGuiDefaults()
	t.BackgroundTransparency = 1
	t.Text = "Text"
	t.TextColor3 = Color3.fromRGB(30, 33, 38)
	t.TextSize = 18
	t.FontFace = Font.fromEnum(Enum.Font.GothamMedium)
	t.TextWrapped = true
	t.TextXAlignment = Enum.TextXAlignment.Left
	t.TextYAlignment = Enum.TextYAlignment.Top
	t.RichText = false
	t.TextScaled = false
	return t
end

-- kind definition fields:
--   className   Roblox class to instantiate
--   display     default Instance.Name and Layers label
--   icon        single-glyph icon shown in Layers / Insert
--   container   may accept child nodes
--   isRoot      only valid as the document root
--   isModifier  non-GuiObject attachment
--   insert      show in the Insert toolbar
--   defaults()  fresh default property map
--   onCreate(n) optional post-create hook
local kinds: { [string]: any } = {}

kinds.Screen = {
	className = "Frame",
	display = "Screen",
	icon = "screen",
	container = true,
	isRoot = true,
	insert = false,
	defaults = function()
		return {
			BackgroundColor3 = Color3.fromRGB(245, 246, 248),
			BackgroundTransparency = 0,
			BorderSizePixel = 0,
			Visible = true,
			-- A ScreenGui doesn't clip; let content live outside the screen rect.
			ClipsDescendants = false,
			-- ScreenGui-level properties (applied to the exported LayerCollector).
			ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
			IgnoreGuiInset = false,
			DisplayOrder = 0,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
			ResetOnSpawn = false,
			Enabled = true,
		}
	end,
}

kinds.Frame = {
	className = "Frame",
	display = "Frame",
	icon = "frame",
	container = true,
	insert = true,
	defaults = function()
		local t = commonGuiDefaults()
		t.ClipsDescendants = true -- frames clip their contents by default
		return t
	end,
}

kinds.Ellipse = {
	className = "Frame",
	display = "Ellipse",
	icon = "ellipse",
	container = true,
	insert = true,
	defaults = function()
		local t = commonGuiDefaults()
		t.Size = UDim2.fromOffset(120, 120)
		return t
	end,
	onCreate = function(node)
		table.insert(node.children, NodeTypes.create("UICorner", { CornerRadius = UDim.new(1, 0) }))
	end,
}

kinds.Text = {
	className = "TextLabel",
	display = "Text",
	icon = "text",
	-- Roblox GuiObjects can all parent children (unlike Figma text), so text is a
	-- container too — which also lets a text label carry auto layout (UIListLayout).
	container = true,
	insert = true,
	defaults = textDefaults,
}

kinds.Button = {
	className = "TextButton",
	display = "Button",
	icon = "button",
	container = true,
	insert = true,
	defaults = function()
		local t = textDefaults()
		t.BackgroundTransparency = 0
		t.BackgroundColor3 = Color3.fromRGB(64, 122, 255)
		t.TextColor3 = Color3.fromRGB(255, 255, 255)
		t.Text = "Button"
		t.TextXAlignment = Enum.TextXAlignment.Center
		t.TextYAlignment = Enum.TextYAlignment.Center
		t.AutoButtonColor = false
		t.Size = UDim2.fromOffset(160, 44)
		return t
	end,
	onCreate = function(node)
		table.insert(node.children, NodeTypes.create("UICorner", { CornerRadius = UDim.new(0, 8) }))
	end,
}

kinds.Input = {
	className = "TextBox",
	display = "Input",
	icon = "input",
	container = true,
	insert = true,
	defaults = function()
		local t = textDefaults()
		t.BackgroundTransparency = 0
		t.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		t.Text = ""
		t.PlaceholderText = "Type here..."
		t.PlaceholderColor3 = Color3.fromRGB(150, 155, 160)
		t.ClearTextOnFocus = false
		t.TextXAlignment = Enum.TextXAlignment.Left
		t.TextYAlignment = Enum.TextYAlignment.Center
		t.Size = UDim2.fromOffset(220, 44)
		return t
	end,
}

kinds.Image = {
	className = "ImageLabel",
	display = "Image",
	icon = "image",
	container = true,
	insert = true,
	defaults = function()
		local t = commonGuiDefaults()
		t.BackgroundTransparency = 1
		t.Image = ""
		t.ImageColor3 = Color3.fromRGB(255, 255, 255)
		t.ImageTransparency = 0
		t.ScaleType = Enum.ScaleType.Stretch
		return t
	end,
}

kinds.ImageButton = {
	className = "ImageButton",
	display = "ImageButton",
	icon = "image",
	container = true,
	insert = false,
	defaults = function()
		local t = kinds.Image.defaults()
		t.AutoButtonColor = false
		return t
	end,
}

kinds.Scroll = {
	className = "ScrollingFrame",
	display = "Scroll",
	icon = "scroll",
	container = true,
	insert = true,
	defaults = function()
		local t = commonGuiDefaults()
		t.Size = UDim2.fromOffset(300, 240)
		t.CanvasSize = UDim2.fromScale(0, 0)
		t.AutomaticCanvasSize = Enum.AutomaticSize.Y
		t.ScrollBarThickness = 6
		t.ScrollBarImageColor3 = Color3.fromRGB(120, 125, 130)
		return t
	end,
}

-- Modifiers ---------------------------------------------------------------

kinds.UICorner = {
	className = "UICorner",
	display = "Corner",
	icon = "corner",
	isModifier = true,
	defaults = function()
		return { CornerRadius = UDim.new(0, 8) }
	end,
}

kinds.UIStroke = {
	className = "UIStroke",
	display = "Stroke",
	icon = "stroke",
	isModifier = true,
	defaults = function()
		return {
			Color = Color3.fromRGB(30, 33, 38),
			Thickness = 1,
			Transparency = 0,
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
			LineJoinMode = Enum.LineJoinMode.Round,
		}
	end,
}

kinds.UIGradient = {
	className = "UIGradient",
	display = "Gradient",
	icon = "gradient",
	isModifier = true,
	defaults = function()
		return {
			Color = ColorSequence.new(Color3.fromRGB(255, 255, 255), Color3.fromRGB(150, 160, 255)),
			Rotation = 90,
			Offset = Vector2.new(0, 0),
		}
	end,
}

kinds.UIListLayout = {
	className = "UIListLayout",
	display = "List Layout",
	icon = "list",
	isModifier = true,
	defaults = function()
		return {
			FillDirection = Enum.FillDirection.Vertical,
			HorizontalAlignment = Enum.HorizontalAlignment.Left,
			VerticalAlignment = Enum.VerticalAlignment.Top,
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}
	end,
}

kinds.UIGridLayout = {
	className = "UIGridLayout",
	display = "Grid Layout",
	icon = "grid",
	isModifier = true,
	defaults = function()
		return {
			-- Pixel-based cells so the grid editor's px fields are meaningful.
			CellSize = UDim2.fromOffset(120, 80),
			CellPadding = UDim2.fromOffset(8, 8),
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
		}
	end,
}

kinds.UIPadding = {
	className = "UIPadding",
	display = "Padding",
	icon = "padding",
	isModifier = true,
	defaults = function()
		return {
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
		}
	end,
}

kinds.UIAspectRatioConstraint = {
	className = "UIAspectRatioConstraint",
	display = "Aspect Ratio",
	icon = "aspect",
	isModifier = true,
	defaults = function()
		return {
			AspectRatio = 1,
			AspectType = Enum.AspectType.FitWithinMaxSize,
			DominantAxis = Enum.DominantAxis.Width,
		}
	end,
}

kinds.UIFlexItem = {
	className = "UIFlexItem",
	display = "Flex",
	icon = "flex",
	isModifier = true,
	defaults = function()
		return {
			FlexMode = Enum.UIFlexMode.Fill,
			GrowRatio = 1,
			ShrinkRatio = 0,
			ItemLineAlignment = Enum.ItemLineAlignment.Automatic,
		}
	end,
}

-- The order shapes appear in the Insert toolbar.
NodeTypes.insertOrder = { "Frame", "Text", "Button", "Image", "Ellipse", "Input", "Scroll" }

-- Reverse lookup: Roblox ClassName -> editor kind, used when importing.
local classToKind: { [string]: string } = {}
for kind, def in pairs(kinds) do
	-- Prefer non-root, GuiObject mappings; Frame should map to "Frame", not "Screen"/"Ellipse".
	if def.className == "Frame" then
		classToKind.Frame = "Frame"
	elseif classToKind[def.className] == nil then
		classToKind[def.className] = kind
	end
end
classToKind.TextLabel = "Text"
classToKind.TextButton = "Button"
classToKind.TextBox = "Input"
classToKind.ImageLabel = "Image"
classToKind.ImageButton = "ImageButton"
classToKind.ScrollingFrame = "Scroll"

function NodeTypes.get(kind: string)
	return kinds[kind]
end

function NodeTypes.isModifierClass(className: string): boolean
	return MODIFIER_CLASSES[className] == true
end

function NodeTypes.kindForClass(className: string): string?
	return classToKind[className]
end

-- Create a fresh node of `kind`. `overrides` shallow-merge onto default props.
function NodeTypes.create(kind: string, overrides: { [string]: any }?)
	local def = kinds[kind]
	assert(def, "[FigBlox] unknown node kind: " .. tostring(kind))

	local Util = require(script.Parent.Util)
	local props = def.defaults()
	if overrides then
		for k, v in pairs(overrides) do
			props[k] = v
		end
	end

	local node = {
		id = Util.newId(),
		kind = kind,
		className = def.className,
		name = def.display or kind,
		locked = false,
		props = props,
		children = {},
	}

	if def.onCreate then
		def.onCreate(node)
	end
	return node
end

return NodeTypes
