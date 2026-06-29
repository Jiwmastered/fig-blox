--!nocheck
-- FigBlox — a Figma-style UI editor for Roblox, packaged as a Studio plugin.
--
-- This Script is the plugin entry point. Argon turns this folder into a Script
-- named "FigBlox" with every module nested inside it (see DESIGN.md). It creates
-- the toolbar button and dockable widget, then boots the editor App lazily the
-- first time the widget is shown.

-- VERSION TEST

local Store = require(script.Core.Store)
-- App is required lazily (in ensureApp) so an error anywhere in the editor module
-- tree can't abort this script before the toolbar button is created — the icon
-- always appears, and any editor error surfaces when you open the widget instead.

local toolbar = plugin:CreateToolbar("FigBlox")
local button = toolbar:CreateButton(
	"FigBlox",
	"Open the FigBlox UI editor",
	"rbxasset://textures/AnimationEditor/icon_addKeyframe.png"
)
button.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Float, -- starts floating
	false, -- not enabled on first load
	false, -- don't override the user's saved enabled state
	1100, -- default float width
	680, -- default float height
	760, -- minimum width
	440 -- minimum height
)

local widget = plugin:CreateDockWidgetPluginGui("FigBloxMain", widgetInfo)
widget.Title = "FigBlox"
widget.Name = "FigBlox"
widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local store = Store.new()
local app: any = nil

local function ensureApp()
	if not app then
		local App = require(script.Editor.App)
		app = App.new(widget, store, plugin)
	end
end

local function setOpen(open: boolean)
	widget.Enabled = open
	button:SetActive(open)
	if open then
		ensureApp()
	end
end

button.Click:Connect(function()
	setOpen(not widget.Enabled)
end)

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	button:SetActive(widget.Enabled)
	if widget.Enabled then
		ensureApp()
	end
end)

-- The widget may already be enabled if Studio restored it from a prior session.
if widget.Enabled then
	ensureApp()
end

plugin.Unloading:Connect(function()
	if app then
		app:destroy()
	end
end)
