-- App: assembles the editor (toolbar + layers + canvas + properties), wires the
-- file actions that touch Studio (export / import via ChangeHistoryService &
-- Selection), provides overlay/drag layers, autosaves to plugin settings, and
-- rebuilds itself when the Studio theme changes.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Icons = require(FigBlox.UI.Icons)
local Drag = require(FigBlox.UI.Drag)
local Keys = require(FigBlox.UI.Keys)
local CursorHint = require(FigBlox.UI.CursorHint)
local Toast = require(FigBlox.UI.Toast)
local Document = require(FigBlox.Core.Document)
local Serializer = require(FigBlox.Core.Serializer)
local Toolbar = require(FigBlox.Editor.Toolbar)
local LayersPanel = require(FigBlox.Editor.LayersPanel)
local PropertiesPanel = require(FigBlox.Editor.PropertiesPanel)
local WorkspacePanel = require(FigBlox.Editor.WorkspacePanel)
local Canvas = require(FigBlox.Editor.Canvas)

local Selection = game:GetService("Selection")
local StarterGui = game:GetService("StarterGui")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local SETTING_KEY = "FigBlox_Document_v1"
local VERSION = "v2.5"

-- Modifier state comes from Keys, which is fed by the key catchers below
-- (UserInputService:IsKeyDown doesn't see keys typed into a dock widget).
local K = Enum.KeyCode
local ctrlDown = Keys.ctrl
local shiftDown = Keys.shift
local altDown = Keys.alt
-- Tool shortcuts: key -> tool (a NodeTypes kind arms draw-to-create).
local TOOL_KEYS = {
	[K.V] = "move", [K.H] = "hand", [K.R] = "Frame", [K.F] = "Frame",
	[K.O] = "Ellipse", [K.T] = "Text", [K.B] = "Button", [K.I] = "Image",
}
local MODIFIER_KEYS = {
	[K.LeftControl] = true, [K.RightControl] = true, [K.LeftShift] = true,
	[K.RightShift] = true, [K.LeftAlt] = true, [K.RightAlt] = true,
}

local App = {}
App.__index = App

function App.new(parent: Instance, store, plugin: Plugin)
	local self = setmetatable({
		parent = parent,
		store = store,
		plugin = plugin,
		connections = {},
	}, App)

	self:_restore()
	self:_build()
	-- Focus tracking for the debug chip is bound once; the keyboard catchers are
	-- (re)bound inside _build because they attach to frames recreated on theme rebuild.
	self:_bindFocusDebug(self.parent)

	self._themeSub = Theme.changed:Connect(function()
		self:_rebuild()
	end)
	self._saveSub = store:subscribe(function(tag)
		if tag == "document" then
			self:_scheduleSave()
		end
	end)
	-- Constraint feedback from the store/canvas surfaces as a bottom-center toast.
	self._noticeSub = store.notice:Connect(function(msg)
		Toast.show(msg)
	end)

	return self
end

function App:_restore()
	local ok, saved = pcall(function()
		return self.plugin:GetSetting(SETTING_KEY)
	end)
	if ok and type(saved) == "table" and saved.children then
		local ok2, doc = pcall(function()
			return Serializer.decode(saved)
		end)
		if ok2 and doc and doc.children then
			self.store.document = doc
			self.store.expanded = { [doc.id] = true }
		end
	end
end

function App:_scheduleSave()
	if self._saveScheduled then
		return
	end
	self._saveScheduled = true
	task.delay(1.0, function()
		self._saveScheduled = false
		pcall(function()
			self.plugin:SetSetting(SETTING_KEY, Serializer.encode(self.store.document))
		end)
	end)
end

function App:_actions()
	local store = self.store
	return {
		onFit = function()
			if self.canvas then
				self.canvas:fitView()
			end
		end,
		onNew = function()
			store:setDocument(Document.new())
			task.defer(function()
				if self.canvas then
					self.canvas:fitView()
				end
			end)
		end,
		onImport = function()
			local picked = Selection:Get()[1]
			if not picked then
				warn("[FigBlox] Select a ScreenGui or GuiObject in the Explorer, then click Import.")
				return
			end
			local doc = Serializer.fromInstance(picked)
			if doc then
				self:_loadImported(doc)
			else
				warn("[FigBlox] Selected instance is not a GUI that can be imported.")
			end
		end,
		-- Import a specific instance clicked in the Workspace browser tab.
		onImportInstance = function(inst)
			local doc = Serializer.fromInstance(inst)
			if not doc then
				warn("[FigBlox] That instance can't be imported.")
				return
			end
			self:_loadImported(doc)
		end,
		onHelp = function()
			self:_showHelp()
		end,
		onPreview = function()
			if self.canvas then
				self.canvas:togglePreview()
			end
		end,
		onExport = function()
			local screen = Serializer.toInstances(store.document)
			local target = Selection:Get()[1]
			local parentInstance: Instance = StarterGui
			if target and (target:IsA("PlayerGui") or target:IsA("StarterGui") or target:IsA("ScreenGui") or target:IsA("Folder")) then
				parentInstance = target
			end
			local recording = ChangeHistoryService:TryBeginRecording("FigBlox Export")
			screen.Parent = parentInstance
			Selection:Set({ screen })
			if recording then
				ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
			end
		end,
	}
end

-- After an import, offer to convert the (often Scale-based) layout to the editor's
-- pixel-primary system, then load it.
function App:_loadImported(doc)
	Widgets.dialog({
		title = "Import GUI",
		message = "Convert positions & sizes to pixels (recommended for this editor), or keep the original Scale-based layout?",
		buttons = {
			{ text = "Keep as-is", onClick = function()
				self:_applyImported(doc)
			end },
			{ text = "Convert to px", primary = true, onClick = function()
				Document.bakeToOffset(doc)
				self:_applyImported(doc)
			end },
		},
	})
end

function App:_applyImported(doc)
	self.store:setDocument(doc)
	if self._selectRightTab then
		self._selectRightTab("design")
	end
	task.defer(function()
		if self.canvas then
			self.canvas:fitView()
		end
	end)
end

-- Update the bottom-left debug readout. `event` (optional) is the latest input event
-- string; the focus state colors the chip green (reading keys) or red (ignoring them).
function App:_updateInputDebug(event: string?)
	if event then
		self._lastInputEvent = event
	end
	local lbl = self.inputDebug
	if not lbl then
		return
	end
	local focused = self._widgetFocused
	lbl.TextColor3 = focused and Color3.fromRGB(120, 210, 140) or Color3.fromRGB(225, 130, 130)
	lbl.Text = "focus " .. (focused and "ON" or "off") .. (self._lastInputEvent and ("  ·  " .. self._lastInputEvent) or "")
end

-- The "?" panel: every keyboard shortcut, grouped, with the plugin version.
function App:_showHelp()
	Widgets.helpModal({
		title = "FigBlox — Keyboard shortcuts",
		footer = VERSION,
		sections = {
			{ heading = "Tools", rows = {
				{ "V", "Move / select" },
				{ "H", "Hand (pan)" },
				{ "F or R", "Frame" },
				{ "T", "Text" },
				{ "O", "Ellipse" },
				{ "B", "Button" },
				{ "I", "Image" },
			} },
			{ heading = "Edit", rows = {
				{ "Ctrl+Z / Ctrl+Shift+Z", "Undo / redo" },
				{ "Ctrl+C / X / V", "Copy / cut / paste" },
				{ "Ctrl+Shift+V", "Paste in place" },
				{ "Ctrl+Alt+C / V", "Copy / paste properties" },
				{ "Ctrl+D  or  D", "Duplicate" },
				{ "Ctrl+G  or  G", "Group" },
				{ "Ctrl+Shift+G", "Ungroup" },
				{ "Ctrl+A", "Select all" },
				{ "Del / Backspace", "Delete" },
				{ "Ctrl+] / [", "Move forward / back" },
				{ "Ctrl+Shift+] / [", "Bring to front / send to back" },
			} },
			{ heading = "Selection & nav", rows = {
				{ "Click", "Select top-level object" },
				{ "Double-click", "Drill into child / edit text" },
				{ "Ctrl+click", "Select deepest object directly" },
				{ "Shift+click / drag", "Add to / bulk select" },
				{ "Enter / Esc", "Drill in / step out" },
				{ "Tab / Shift+Tab", "Next / previous sibling" },
				{ "Arrows", "Nudge 1px (Shift = 10px)" },
				{ "Shift+A", "Add auto layout / wrap selection" },
			} },
			{ heading = "View", rows = {
				{ "Ctrl + / -", "Zoom in / out" },
				{ "Ctrl+0", "Zoom to 100%" },
				{ "Shift+1", "Zoom to fit" },
				{ "Space + drag", "Pan" },
				{ "Scroll", "Zoom at cursor" },
			} },
		},
	})
end

function App:_build()
	local pal = Theme.palette()
	local M = Theme.metrics

	-- Panel UI state persists across theme rebuilds (kept on self).
	if self.leftWidth == nil then
		self.leftWidth = M.leftPanelW
	end
	if self.rightWidth == nil then
		self.rightWidth = M.rightPanelW
	end
	if self.leftVisible == nil then
		self.leftVisible = true
	end
	if self.rightVisible == nil then
		self.rightVisible = true
	end

	local root = Create("Frame", {
		Name = "FigBloxRoot",
		BackgroundColor3 = pal.windowBg,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = self.parent,
	})
	self.root = root

	-- Toolbar
	local toolbarContainer = Create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, M.headerH),
		ZIndex = 2,
		Parent = root,
	})
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 0, 0, M.headerH),
		Size = UDim2.new(1, 0, 0, 1),
		ZIndex = 2,
		Parent = root,
	})

	-- Body: the canvas fills it; the side panels float on top (higher ZIndex), so
	-- collapsing a panel reveals full-bleed canvas underneath and the left panel
	-- always sits above the canvas (as requested).
	local body = Create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, M.headerH + 1),
		Size = UDim2.new(1, 0, 1, -(M.headerH + 1)),
		Parent = root,
	})
	self.body = body

	local center = Create("Frame", {
		BackgroundColor3 = pal.canvasBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 1,
		Parent = body,
	})

	local left = Create("Frame", {
		Name = "LeftPanel",
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		-- Active so clicks on empty panel area are sunk here, not passed through to
		-- the full-bleed canvas catcher below. ZIndex 11 > the right panel's 10 so the
		-- left panel wins any overlap (renders on top), as requested.
		Active = true,
		Size = UDim2.new(0, self.leftWidth, 1, 0),
		ZIndex = 11,
		Parent = body,
	})
	self.leftPanel = left
	Create("Frame", { -- right edge border
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, 1, 1, 0),
		ZIndex = 12,
		Parent = left,
	})
	-- Resize gripper: drag the left panel's right edge to change its width.
	local grip = Create("TextButton", {
		Name = "Grip",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, 7, 1, 0),
		ZIndex = 12,
		Parent = left,
	})
	self:_bindPanelResize(grip)

	local rightPanel = Create("Frame", {
		Name = "RightPanel",
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Active = true, -- sink input over the panel (floats above the canvas)
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, self.rightWidth, 1, 0),
		ZIndex = 10,
		Parent = body,
	})
	self.rightPanel = rightPanel
	Create("Frame", { -- left edge border
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.fromScale(0, 0),
		Size = UDim2.new(0, 1, 1, 0),
		ZIndex = 11,
		Parent = rightPanel,
	})

	-- Collapse toggles float in the canvas margin next to each panel.
	self.leftToggle = self:_makeToggle(body, function()
		self:toggleLeft()
	end)
	self.rightToggle = self:_makeToggle(body, function()
		self:toggleRight()
	end)

	-- Overlay (popups) + drag-capture layer, above everything.
	local overlay = Create("Frame", {
		Name = "Overlay",
		BackgroundTransparency = 1,
		Active = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 100,
		Parent = root,
	})
	Widgets.setOverlay(overlay)

	local dragLayer = Create("Frame", {
		Name = "DragLayer",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 400,
		Visible = false,
		Parent = root,
	})
	Drag.setLayer(dragLayer)
	self.dragLayer = dragLayer

	-- Context-cursor layer: below popups/drag, above everything interactive.
	local hintLayer = Create("Frame", {
		Name = "CursorHintLayer",
		BackgroundTransparency = 1,
		Active = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 390,
		Parent = root,
	})
	CursorHint.setLayer(hintLayer)
	CursorHint.setDragLayer(dragLayer)

	-- Toast layer: transient constraint-feedback messages, bottom-center. Below
	-- popups/drag so it never blocks input.
	local toastLayer = Create("Frame", {
		Name = "ToastLayer",
		BackgroundTransparency = 1,
		Active = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 380,
		Parent = root,
	})
	Toast.setLayer(toastLayer)

	-- Version stamp in the bottom-right corner (non-interactive; above panels but
	-- below popups/drag so it never blocks input).
	Create("TextLabel", {
		Name = "VersionLabel",
		Text = VERSION,
		Active = false,
		BackgroundTransparency = 1,
		FontFace = Theme.font.regular,
		TextSize = 11,
		TextColor3 = pal.dimText,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextYAlignment = Enum.TextYAlignment.Bottom,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -10, 1, -4),
		Size = UDim2.fromOffset(90, 14),
		ZIndex = 90,
		Parent = root,
	})

	-- Debug: a tiny bottom-left readout of the focus gate + last input event, so the
	-- "is the plugin reading my keys?" behavior is visible at a glance.
	self.inputDebug = Create("TextLabel", {
		Name = "InputDebug",
		Text = "focus —",
		Active = false,
		BackgroundColor3 = pal.panelBg,
		BackgroundTransparency = 0.2,
		FontFace = Theme.font.regular,
		TextSize = 11,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 8, 1, -6),
		Size = UDim2.fromOffset(200, 18),
		ZIndex = 90,
		Parent = root,
		Children = { Widgets.corner(4), Widgets.stroke(pal.border, 1), Widgets.padding({ left = 6, right = 6 }) },
	})
	self:_updateInputDebug()

	-- Panels
	local actions = self:_actions()
	self.toolbar = Toolbar.new(toolbarContainer, self.store, actions)
	self.layers = LayersPanel.new(left, self.store)
	self.canvas = Canvas.new(center, self.store)
	self:_buildRightTabs(rightPanel, actions)

	self:_layout(false)
	-- Bind keyboard catchers to the now-created surfaces (canvas catcher, panels, root).
	self:_attachKeyCatchers()
end

-- The right panel switches between the inspector (Design) and a browser of the
-- GUIs already in the place (Assets), via a tab bar.
function App:_buildRightTabs(rightPanel, actions)
	local pal = Theme.palette()
	local tabH = 28

	local tabBar = Create("Frame", {
		BackgroundColor3 = pal.headerBg,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, tabH),
		ZIndex = 12,
		Parent = rightPanel,
		Children = { Widgets.hlist(0) },
	})
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, tabH),
		Size = UDim2.new(1, 0, 0, 1),
		ZIndex = 12,
		Parent = rightPanel,
	})

	local designContent = Create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, tabH + 1),
		Size = UDim2.new(1, 0, 1, -(tabH + 1)),
		Parent = rightPanel,
	})
	local assetsContent = Create("Frame", {
		BackgroundTransparency = 1,
		Visible = false,
		Position = UDim2.fromOffset(0, tabH + 1),
		Size = UDim2.new(1, 0, 1, -(tabH + 1)),
		Parent = rightPanel,
	})

	local tabs = {}
	local function makeTab(name, text, order)
		local btn = Create("TextButton", {
			Text = text,
			FontFace = Theme.font.medium,
			TextSize = 12,
			TextColor3 = pal.subText,
			AutoButtonColor = false,
			BackgroundColor3 = pal.headerBg,
			BackgroundTransparency = 1,
			Size = UDim2.new(0.5, 0, 1, 0),
			LayoutOrder = order,
			Parent = tabBar,
		})
		local underline = Create("Frame", {
			BackgroundColor3 = pal.accent,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.fromScale(0, 1),
			Size = UDim2.new(1, 0, 0, 2),
			Visible = false,
			Parent = btn,
		})
		tabs[name] = { btn = btn, underline = underline }
		btn.Activated:Connect(function()
			self._selectRightTab(name)
		end)
	end
	makeTab("design", "Design", 1)
	makeTab("assets", "Assets", 2)

	self._selectRightTab = function(name)
		designContent.Visible = name == "design"
		assetsContent.Visible = name == "assets"
		for n, t in pairs(tabs) do
			local active = n == name
			t.underline.Visible = active
			t.btn.TextColor3 = active and pal.text or pal.subText
		end
		if name == "assets" and self.workspacePanel then
			self.workspacePanel:refresh()
		end
	end

	self.properties = PropertiesPanel.new(designContent, self.store)
	self.workspacePanel = WorkspacePanel.new(assetsContent, self.store, actions)
	self._selectRightTab("design")
end

-- A small floating round button used for panel collapse toggles.
function App:_makeToggle(parent, onClick)
	local pal = Theme.palette()
	local btn = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.button,
		Size = UDim2.fromOffset(20, 20),
		ZIndex = 60,
		Parent = parent,
		Children = { Widgets.corner(5), Widgets.stroke(pal.border, 1) },
	})
	btn.Activated:Connect(onClick)
	return btn
end

-- Point a toggle's chevron right (expand) or left (collapse).
function App:_setChevron(btn, pointRight: boolean)
	local pal = Theme.palette()
	local existing = btn:FindFirstChild("Chev")
	if existing then
		existing:Destroy()
	end
	local icon = Icons.chevronRight(pal.text)
	icon.Name = "Chev"
	icon.Rotation = pointRight and 0 or 180
	icon.Parent = btn
end

-- Reflow the floating panels + toggles from the visibility/width state. When
-- `refit`, re-centre the canvas in the new visible gap.
function App:_layout(refit: boolean)
	local lw = self.leftVisible and self.leftWidth or 0
	local rw = self.rightVisible and self.rightWidth or 0

	self.leftPanel.Visible = self.leftVisible
	self.leftPanel.Size = UDim2.new(0, self.leftWidth, 1, 0)
	self.rightPanel.Visible = self.rightVisible
	self.rightPanel.Size = UDim2.new(0, self.rightWidth, 1, 0)

	self.leftToggle.Position = UDim2.fromOffset(lw + 8, 8)
	self:_setChevron(self.leftToggle, not self.leftVisible)
	self.rightToggle.AnchorPoint = Vector2.new(1, 0)
	self.rightToggle.Position = UDim2.new(1, -(rw + 8), 0, 8)
	self:_setChevron(self.rightToggle, self.rightVisible)

	if self.canvas then
		self.canvas:setInsets(lw, rw)
		if refit then
			self.canvas:fitView()
		end
	end
end

function App:toggleLeft()
	self.leftVisible = not self.leftVisible
	self:_layout(true)
end

function App:toggleRight()
	self.rightVisible = not self.rightVisible
	self:_layout(true)
end

-- Drag the left panel's right edge to resize it (live; no canvas re-fit so the
-- view doesn't jump while dragging — only the inset is updated).
function App:_bindPanelResize(grip)
	grip.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local startX = input.Position.X
		local startW = self.leftWidth
		Drag.begin(input, function(pos)
			self.leftWidth = math.clamp(startW + (pos.X - startX), 180, 560)
			self:_layout(false)
		end)
	end)
end

-- Track window focus purely for the debug chip (input delivery itself is handled by
-- the per-frame catchers below, which only fire while the widget is focused).
function App:_bindFocusDebug(widget)
	self._widgetFocused = true
	if widget:IsA("PluginGui") then
		table.insert(self.connections, widget.WindowFocused:Connect(function()
			self._widgetFocused = true
			self:_updateInputDebug("window focus")
		end))
		table.insert(self.connections, widget.WindowFocusReleased:Connect(function()
			self._widgetFocused = false
			Keys.clear() -- key-ups while unfocused are never delivered; don't let modifiers stick
			self:_updateInputDebug("window blur")
		end))
	end
end

-- Attach the keyboard handler to the widget's main surfaces. A GuiObject's
-- InputBegan delivers keyboard events only while the widget itself is focused (the
-- user has clicked into it) — the reliable, focus-scoped path. UserInputService is
-- deliberately NOT used: in Studio it only delivers input while the 3D *viewport* is
-- focused, which is exactly backwards for a dock widget. Re-attached every build
-- because the frames are recreated on a theme rebuild.
function App:_attachKeyCatchers()
	if self._keyConns then
		for _, c in ipairs(self._keyConns) do
			c:Disconnect()
		end
	end
	self._keyConns = {}

	-- The surfaces a click can land on (each is the focusable target for keys typed
	-- right after). No event bubbling, so we bind to all of them.
	local targets = { self.root }
	if self.canvas then
		table.insert(targets, self.canvas.catcher)
	end
	table.insert(targets, self.leftPanel)
	table.insert(targets, self.rightPanel)
	for _, panel in ipairs({ self.layers, self.properties, self.workspacePanel }) do
		if panel and panel.scroller then
			table.insert(targets, panel.scroller)
		end
	end

	for _, t in ipairs(targets) do
		if t then
			table.insert(self._keyConns, t.InputBegan:Connect(function(input)
				Keys.press(input) -- track modifier state for Ctrl/Shift/Alt-clicks & combos
				self:_handleKey(input)
			end))
			table.insert(self._keyConns, t.InputEnded:Connect(function(input)
				Keys.release(input)
			end))
		end
	end

	-- The drag layer covers everything while a drag is active; feed key state only
	-- (no shortcuts mid-drag) so holding/releasing Shift or Alt during a drag works.
	if self.dragLayer then
		table.insert(self._keyConns, self.dragLayer.InputBegan:Connect(Keys.press))
		table.insert(self._keyConns, self.dragLayer.InputEnded:Connect(Keys.release))
	end
end

-- Run a keyboard shortcut from a GuiObject InputBegan. Only keyboard inputs reach
-- here, and only while focused; a focused TextBox swallows keys itself, so typing in
-- a rename/property field never triggers a shortcut (no gameProcessed check needed).
function App:_handleKey(input)
	if input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end
	local store = self.store
	local key = input.KeyCode
	-- One physical keypress is delivered to EVERY surface under the mouse (the
	-- canvas catcher AND the root beneath it, a panel AND its scroller), and the
	-- catchers bind them all — so without dedup each shortcut ran twice (Ctrl+D
	-- duplicated 2×, arrows nudged 2px, Esc stepped out two levels, double undo…).
	-- The same event carries the same InputObject; a tiny same-key window covers
	-- any path that delivers a fresh object.
	local now = os.clock()
	if input == self._lastKeyEvent or (key == self._lastKeyCode and now - (self._lastKeyT or 0) < 0.03) then
		return
	end
	self._lastKeyEvent = input
	self._lastKeyCode = key
	self._lastKeyT = now
	if MODIFIER_KEYS[key] then
		return -- ignore the bare modifier keys themselves
	end
	-- Escape closes the on-canvas device preview first (before it steps out of a
	-- selection), so it doubles as the preview's dismiss key.
	if key == K.Escape and self.canvas and self.canvas:previewOpen() then
		self.canvas:togglePreview()
		return
	end
	self:_updateInputDebug("key " .. key.Name)
	local function primaryId()
		local p = store:primary()
		return p and p.id
	end

	if ctrlDown() then
		if key == K.Z then
			if shiftDown() then store:redo() else store:undo() end
		elseif key == K.Y then
			store:redo()
		elseif key == K.D then
			store:duplicateSelection()
		elseif key == K.C then
			if altDown() then store:copyProperties() else store:copySelection() end
		elseif key == K.X then
			store:cutSelection()
		elseif key == K.V then
			if altDown() then -- Ctrl+Alt+V = paste properties (Figma)
				store:pasteProperties()
			else
				store:paste(shiftDown()) -- Ctrl+Shift+V = paste in place
			end
		elseif key == K.G then
			if shiftDown() then
				store:ungroupSelection()
			else
				store:groupSelection()
			end
		elseif key == K.A then
			store:selectAll()
		elseif key == K.RightBracket then
			local id = primaryId()
			if id then
				if shiftDown() then store:bringToFront(id) else store:reorder(id, 1) end
			end
		elseif key == K.LeftBracket then
			local id = primaryId()
			if id then
				if shiftDown() then store:sendToBack(id) else store:reorder(id, -1) end
			end
		elseif key == K.Equals or key == K.KeypadPlus then
			if self.canvas then self.canvas:zoomBy(1.2) end
		elseif key == K.Minus or key == K.KeypadMinus then
			if self.canvas then self.canvas:zoomBy(1 / 1.2) end
		elseif key == K.Zero then
			if self.canvas then self.canvas:setZoom(1) end
		end
		return
	end

	if key == K.Delete or key == K.Backspace then
		store:deleteSelection()
	elseif key == K.Escape then
		if store:primary() then
			store:selectParent() -- step out one level (clears at top level)
		else
			store:clearSelection()
		end
	elseif key == K.Return or key == K.KeypadEnter then
		if shiftDown() then
			store:selectParent()
		else
			store:drillSelection()
		end
	elseif key == K.Tab then
		store:selectSibling(shiftDown() and -1 or 1)
	elseif key == K.Up then
		store:nudgeSelection(0, shiftDown() and -10 or -1)
	elseif key == K.Down then
		store:nudgeSelection(0, shiftDown() and 10 or 1)
	elseif key == K.Left then
		store:nudgeSelection(shiftDown() and -10 or -1, 0)
	elseif key == K.Right then
		store:nudgeSelection(shiftDown() and 10 or 1, 0)
	elseif shiftDown() and key == K.One then
		if self.canvas then self.canvas:fitView() end
	elseif shiftDown() and key == K.Zero then
		if self.canvas then self.canvas:setZoom(1) end
	elseif shiftDown() and key == K.A then
		store:applyAutoLayout() -- Figma: add auto layout / wrap selection in one
	elseif key == K.D then
		store:duplicateSelection() -- single-key alternative to Ctrl+D
	elseif key == K.G then
		store:groupSelection() -- single-key alternative to Ctrl+G
	elseif TOOL_KEYS[key] then
		store:setTool(TOOL_KEYS[key])
	end
end

function App:_rebuild()
	-- Theme changed: tear down the view (store/document untouched) and rebuild.
	Widgets.closePopups()
	if self.toolbar then
		self.toolbar:destroy()
	end
	if self.canvas then
		self.canvas:destroy()
	end
	if self.layers then
		self.layers:destroy()
	end
	if self.properties then
		self.properties:destroy()
	end
	if self.workspacePanel then
		self.workspacePanel:destroy()
	end
	if self.root then
		self.root:Destroy()
	end
	self:_build()
	task.defer(function()
		if self.canvas then
			self.canvas:fitView()
		end
	end)
end

function App:destroy()
	if self._themeSub then
		self._themeSub:Disconnect()
	end
	if self._saveSub then
		self._saveSub:Disconnect()
	end
	if self._noticeSub then
		self._noticeSub:Disconnect()
	end
	if self._keyConns then
		for _, conn in ipairs(self._keyConns) do
			conn:Disconnect()
		end
		table.clear(self._keyConns)
	end
	for _, conn in ipairs(self.connections) do
		conn:Disconnect()
	end
	table.clear(self.connections)
	if self.toolbar then
		self.toolbar:destroy()
	end
	if self.canvas then
		self.canvas:destroy()
	end
	if self.layers then
		self.layers:destroy()
	end
	if self.properties then
		self.properties:destroy()
	end
	if self.workspacePanel then
		self.workspacePanel:destroy()
	end
	if self.root then
		self.root:Destroy()
	end
end

return App
