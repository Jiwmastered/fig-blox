-- Canvas: the center editing surface.
--
-- Layout (all inside `viewport`, which clips):
--   world  (ZIndex 1)  carries a UIScale (zoom); positioned by pan; holds the
--                      artboard sized to the document's reference resolution.
--   catcher(ZIndex 10) transparent TextButton that sinks input for select / move
--                      / pan / zoom and does Lua hit-testing against node rects.
--   handles(ZIndex 20) selection outline + resize handles (built by Handles).
--
-- Designed content uses Scale, so changing the artboard's pixel size (zoom)
-- scales children proportionally; the UIScale additionally scales any offsets.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Util = require(FigBlox.Core.Util)
local Document = require(FigBlox.Core.Document)
local Renderer = require(FigBlox.Editor.Renderer)
local Handles = require(FigBlox.Editor.Handles)

local UserInputService = game:GetService("UserInputService")

local Canvas = {}
Canvas.__index = Canvas

local function shiftHeld(): boolean
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
end

function Canvas.new(container: Instance, store)
	local self = setmetatable({ store = store }, Canvas)
	local pal = Theme.palette()

	self.viewport = Create("Frame", {
		Name = "Viewport",
		BackgroundColor3 = pal.canvasBg,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Size = UDim2.fromScale(1, 1),
		Parent = container,
	})

	self.world = Create("Frame", {
		Name = "World",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(1280, 720),
		Position = UDim2.fromOffset(0, 0),
		ZIndex = 1,
		Parent = self.viewport,
	})
	self.uiscale = Create("UIScale", { Scale = 1, Parent = self.world })

	self.artboard = Create("Frame", {
		Name = "Artboard",
		BackgroundColor3 = Color3.fromRGB(245, 246, 248),
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 1,
		Parent = self.world,
		Children = { Widgets.stroke(pal.border, 1) },
	})

	self.catcher = Create("TextButton", {
		Name = "InputCatcher",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 10,
		Parent = self.viewport,
	})

	self.renderer = Renderer.new(self.artboard)
	self.handles = Handles.new(self.viewport, store, self.renderer)

	-- zoom readout (bottom-left, unscaled)
	self.zoomLabel = Create("TextLabel", {
		Text = "100%",
		BackgroundColor3 = pal.panelBg,
		BackgroundTransparency = 0.2,
		FontFace = Theme.font.regular,
		TextSize = 12,
		TextColor3 = pal.subText,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 8, 1, -8),
		Size = UDim2.fromOffset(56, 20),
		ZIndex = 30,
		Parent = self.viewport,
		Children = { Widgets.corner(4) },
	})

	self:_bindInput()

	self._sub = store:subscribe(function(tag)
		if tag == "document" then
			self.renderer:render(store.document)
			self.handles:update()
		elseif tag == "view" then
			self:applyView()
		elseif tag == "selection" then
			self.handles:update()
		end
	end)

	self._didFit = false
	self.viewport:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if not self._didFit and self.viewport.AbsoluteSize.X > 1 then
			self:fitView()
		end
		self.handles:update()
	end)

	self.renderer:render(store.document)
	self:applyView()
	-- Fit once the viewport has a real size (widget may not be visible yet).
	task.defer(function()
		self:fitView()
	end)

	return self
end

function Canvas:applyView()
	local v = self.store.view
	local cs = self.store:getCanvasSize()
	self.world.Size = UDim2.fromOffset(cs.X, cs.Y)
	self.world.Position = UDim2.fromOffset(v.panX, v.panY)
	self.uiscale.Scale = v.zoom
	self.zoomLabel.Text = tostring(math.floor(v.zoom * 100 + 0.5)) .. "%"
	self.handles:update()
end

function Canvas:fitView()
	local vp = self.viewport.AbsoluteSize
	local cs = self.store:getCanvasSize()
	if vp.X <= 1 or vp.Y <= 1 then
		return
	end
	local margin = 48
	local zoom = math.min((vp.X - margin) / cs.X, (vp.Y - margin) / cs.Y)
	zoom = Util.clamp(zoom, 0.05, 8)
	self._didFit = true
	self.store:setView({
		zoom = zoom,
		panX = (vp.X - cs.X * zoom) / 2,
		panY = (vp.Y - cs.Y * zoom) / 2,
	})
end

function Canvas:zoomAt(factor: number, focusX: number, focusY: number)
	local v = self.store.view
	local oldZoom = v.zoom
	local newZoom = Util.clamp(oldZoom * factor, 0.05, 8)
	if newZoom == oldZoom then
		return
	end
	local relX = focusX - self.viewport.AbsolutePosition.X
	local relY = focusY - self.viewport.AbsolutePosition.Y
	local cx = (relX - v.panX) / oldZoom
	local cy = (relY - v.panY) / oldZoom
	self.store:setView({
		zoom = newZoom,
		panX = relX - cx * newZoom,
		panY = relY - cy * newZoom,
	})
end

-- Topmost, deepest, visible, unlocked node under the widget-space point.
function Canvas:hitTest(px: number, py: number): string?
	local idMap = self.renderer.idMap
	local root = self.store.document
	local result: string? = nil

	local function rec(node, visible: boolean)
		local nodeVisible = visible and (node == root or node.props.Visible ~= false)
		for i = #node.children, 1, -1 do
			rec(node.children[i], nodeVisible)
			if result then
				return
			end
		end
		if node ~= root and nodeVisible and not node.locked then
			local inst = idMap[node.id]
			if inst and inst:IsA("GuiObject") then
				local ap, asz = inst.AbsolutePosition, inst.AbsoluteSize
				if Util.pointInRect(px, py, ap.X, ap.Y, asz.X, asz.Y) then
					result = node.id
					return
				end
			end
		end
	end

	rec(root, true)
	return result
end

function Canvas:_beginMove(startMouse: Vector2)
	local store = self.store
	-- snapshot starting positions of all selected nodes
	local starts = {}
	for _, node in ipairs(store:getSelectedNodes()) do
		starts[node.id] = node.props.Position or UDim2.new()
	end
	local recorded = false

	Drag.begin(function(pos)
		local dx = pos.X - startMouse.X
		local dy = pos.Y - startMouse.Y
		if dx == 0 and dy == 0 then
			return
		end
		if not recorded then
			-- Record once, on the first real movement, so a click-to-select that
			-- doesn't drag never produces an empty undo step.
			store:record()
			recorded = true
		end
		for id, startPos in pairs(starts) do
			local _, parent = Document.find(store.document, id)
			local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
			local pSize = parentInst.AbsoluteSize
			local nsx = startPos.X.Scale + dx / math.max(1, pSize.X)
			local nsy = startPos.Y.Scale + dy / math.max(1, pSize.Y)
			store:setProp(id, "Position",
				UDim2.new(Util.round(nsx, 4), startPos.X.Offset, Util.round(nsy, 4), startPos.Y.Offset))
		end
		self.handles:update()
	end)
end

function Canvas:_beginPan(startMouse: Vector2)
	local v = self.store.view
	local startPanX, startPanY = v.panX, v.panY
	Drag.begin(function(pos)
		self.store:setView({
			panX = startPanX + (pos.X - startMouse.X),
			panY = startPanY + (pos.Y - startMouse.Y),
		})
	end)
end

function Canvas:_bindInput()
	local store = self.store

	self.catcher.InputBegan:Connect(function(input)
		local pos = Vector2.new(input.Position.X, input.Position.Y)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			Widgets.closePopups()
			local hitId = self:hitTest(pos.X, pos.Y)
			if hitId then
				if shiftHeld() then
					store:toggleSelection(hitId)
				elseif not store:isSelected(hitId) then
					store:selectOnly(hitId)
				end
				if store:isSelected(hitId) then
					self:_beginMove(pos)
				end
			else
				store:clearSelection()
			end
		elseif input.UserInputType == Enum.UserInputType.MouseButton2
			or input.UserInputType == Enum.UserInputType.MouseButton3
		then
			self:_beginPan(pos)
		end
	end)

	self.catcher.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseWheel then
			local factor = input.Position.Z > 0 and 1.12 or (1 / 1.12)
			self:zoomAt(factor, input.Position.X, input.Position.Y)
		end
	end)
end

function Canvas:destroy()
	if self._sub then
		self._sub:Disconnect()
	end
	self.viewport:Destroy()
end

return Canvas
