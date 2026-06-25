-- Theme: Studio-theme-aware colors, fonts and metrics for the plugin chrome.
-- Panels read Theme.palette() at build time and rebuild when Theme.changed fires
-- (the user toggled Studio between Light/Dark).

local FigBlox = script:FindFirstAncestor("FigBlox")
local Signal = require(FigBlox.Core.Signal)

local Theme = {}
Theme.changed = Signal.new()

local StudioSettings = settings().Studio

local Color = Enum.StudioStyleGuideColor
local Mod = Enum.StudioStyleGuideModifier

local function c(guideColor, modifier): Color3
	local theme = StudioSettings.Theme
	if modifier then
		return theme:GetColor(guideColor, modifier)
	end
	return theme:GetColor(guideColor)
end

Theme.raw = c

-- Fresh palette computed from the current Studio theme.
function Theme.palette()
	return {
		windowBg = c(Color.MainBackground),
		panelBg = c(Color.MainBackground),
		headerBg = c(Color.Titlebar),
		canvasBg = c(Color.ViewPortBackground),

		text = c(Color.MainText),
		subText = c(Color.SubText),
		dimText = c(Color.DimmedText),

		border = c(Color.Border),
		divider = c(Color.Border),

		inputBg = c(Color.InputFieldBackground),
		inputBorder = c(Color.Border),

		button = c(Color.Button),
		buttonHover = c(Color.Button, Mod.Hover),
		buttonDown = c(Color.Button, Mod.Pressed),
		buttonText = c(Color.ButtonText),

		itemHover = c(Color.Item, Mod.Hover),
		selected = c(Color.Item, Mod.Selected),
		selectedText = c(Color.MainText, Mod.Selected),

		accent = c(Color.DialogMainButton),
		accentText = c(Color.DialogMainButtonText),
		link = c(Color.LinkText),
		danger = c(Color.ErrorText),

		scrollbar = c(Color.ScrollBar),
	}
end

function Theme.isDark(): boolean
	local bg = c(Color.MainBackground)
	return (0.2126 * bg.R + 0.7152 * bg.G + 0.0722 * bg.B) < 0.5
end

Theme.metrics = {
	headerH = 34,
	rowH = 26,
	fieldH = 22,
	pad = 8,
	smallPad = 4,
	indent = 14,
	sectionH = 26,
	leftPanelW = 240,
	rightPanelW = 256,
	handleSize = 9,
}

Theme.font = {
	regular = Font.fromEnum(Enum.Font.Gotham),
	medium = Font.fromEnum(Enum.Font.GothamMedium),
	bold = Font.fromEnum(Enum.Font.GothamBold),
	mono = Font.fromEnum(Enum.Font.RobotoMono),
}

StudioSettings.ThemeChanged:Connect(function()
	Theme.changed:Fire()
end)

return Theme
