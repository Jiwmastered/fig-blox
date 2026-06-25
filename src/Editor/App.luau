-- App: assembles the editor (toolbar + layers + canvas + properties), wires the
-- file actions that touch Studio (export / import via ChangeHistoryService &
-- Selection), provides overlay/drag layers, autosaves to plugin settings, and
-- rebuilds itself when the Studio theme changes.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Document = require(FigBlox.Core.Document)
local Serializer = require(FigBlox.Core.Serializer)
local Toolbar = require(FigBlox.Editor.Toolbar)
local LayersPanel = require(FigBlox.Editor.LayersPanel)
local PropertiesPanel = require(FigBlox.Editor.PropertiesPanel)
local Canvas = require(FigBlox.Editor.Canvas)

local Selection = game:GetService("Selection")
local StarterGui = game:GetService("StarterGui")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local UserInputService = game:GetService("UserInputService")

local SETTING_KEY = "FigBlox_Document_v1"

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

	self._themeSub = Theme.changed:Connect(function()
		self:_rebuild()
	end)
	self._saveSub = store:subscribe(function(tag)
		if tag == "document" then
			self:_scheduleSave()
		end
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
				store:setDocument(doc)
				task.defer(function()
					if self.canvas then
						self.canvas:fitView()
					end
				end)
			else
				warn("[FigBlox] Selected instance is not a GUI that can be imported.")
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

function App:_build()
	local pal = Theme.palette()
	local M = Theme.metrics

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
		Parent = root,
	})
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 0, 0, M.headerH),
		Size = UDim2.new(1, 0, 0, 1),
		Parent = root,
	})

	-- Body
	local body = Create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, M.headerH + 1),
		Size = UDim2.new(1, 0, 1, -(M.headerH + 1)),
		Parent = root,
	})

	local left = Create("Frame", {
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Size = UDim2.new(0, M.leftPanelW, 1, 0),
		Parent = body,
	})
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(M.leftPanelW, 0),
		Size = UDim2.new(0, 1, 1, 0),
		Parent = body,
	})
	local center = Create("Frame", {
		BackgroundColor3 = pal.canvasBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Position = UDim2.fromOffset(M.leftPanelW + 1, 0),
		Size = UDim2.new(1, -(M.leftPanelW + M.rightPanelW + 2), 1, 0),
		Parent = body,
	})
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -M.rightPanelW, 0, 0),
		Size = UDim2.new(0, 1, 1, 0),
		Parent = body,
	})
	local rightPanel = Create("Frame", {
		BackgroundColor3 = pal.panelBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, M.rightPanelW, 1, 0),
		Parent = body,
	})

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

	-- Panels
	self.toolbar = Toolbar.new(toolbarContainer, self.store, self:_actions())
	self.layers = LayersPanel.new(left, self.store)
	self.canvas = Canvas.new(center, self.store)
	self.properties = PropertiesPanel.new(rightPanel, self.store)

	self:_bindShortcuts(self.parent)
end

function App:_bindShortcuts(widget)
	local store = self.store
	local K = Enum.KeyCode
	local function ctrl()
		return UserInputService:IsKeyDown(K.LeftControl) or UserInputService:IsKeyDown(K.RightControl)
	end
	local function shift()
		return UserInputService:IsKeyDown(K.LeftShift) or UserInputService:IsKeyDown(K.RightShift)
	end
	local function primaryId()
		local p = store:primary()
		return p and p.id
	end

	-- Tool shortcuts: key -> tool (a NodeTypes kind arms draw-to-create).
	local toolKeys = {
		[K.V] = "move",
		[K.H] = "hand",
		[K.R] = "Frame",
		[K.F] = "Frame",
		[K.O] = "Ellipse",
		[K.T] = "Text",
		[K.B] = "Button",
		[K.I] = "Image",
	}

	widget.InputBegan:Connect(function(input, gameProcessed)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		if gameProcessed then
			return -- a TextBox (rename / property field) is capturing keys
		end
		local key = input.KeyCode

		if ctrl() then
			if key == K.Z then
				if shift() then store:redo() else store:undo() end
			elseif key == K.Y then
				store:redo()
			elseif key == K.D then
				store:duplicateSelection()
			elseif key == K.C then
				store:copySelection()
			elseif key == K.X then
				store:cutSelection()
			elseif key == K.V then
				store:paste(shift()) -- Ctrl+Shift+V = paste in place
			elseif key == K.G then
				if shift() then
					store:ungroupSelection()
				else
					store:groupSelection()
				end
			elseif key == K.A then
				store:selectAll()
			elseif key == K.RightBracket then
				local id = primaryId()
				if id then
					if shift() then store:bringToFront(id) else store:reorder(id, 1) end
				end
			elseif key == K.LeftBracket then
				local id = primaryId()
				if id then
					if shift() then store:sendToBack(id) else store:reorder(id, -1) end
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
			if shift() then
				store:selectParent()
			else
				store:drillSelection()
			end
		elseif key == K.Tab then
			store:selectSibling(shift() and -1 or 1)
		elseif key == K.Up then
			store:nudgeSelection(0, shift() and -10 or -1)
		elseif key == K.Down then
			store:nudgeSelection(0, shift() and 10 or 1)
		elseif key == K.Left then
			store:nudgeSelection(shift() and -10 or -1, 0)
		elseif key == K.Right then
			store:nudgeSelection(shift() and 10 or 1, 0)
		elseif shift() and key == K.One then
			if self.canvas then self.canvas:fitView() end
		elseif shift() and key == K.Zero then
			if self.canvas then self.canvas:setZoom(1) end
		elseif toolKeys[key] then
			store:setTool(toolKeys[key])
		end
	end)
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
	if self.toolbar then
		self.toolbar:destroy()
	end
	if self.root then
		self.root:Destroy()
	end
end

return App
