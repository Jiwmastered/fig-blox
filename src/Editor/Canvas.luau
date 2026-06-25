-- Canvas: the center editing surface.
--
-- Layout (all inside `viewport`, which clips):
--   world   (ZIndex 1)  carries a UIScale (zoom); positioned by pan; holds the
--                       artboard sized to the document's reference resolution.
--   catcher (ZIndex 10) transparent TextButton that sinks input for select /
--                       move / marquee / pan / zoom and does Lua hit-testing.
--   hover   (ZIndex 18) thin highlight of the element a click would select.
--   handles (ZIndex 20) selection outline + resize handles (built by Handles).
--   marquee (ZIndex 24) rubber-band selection rectangle.
--   guides  (ZIndex 26) red alignment guides while dragging.
--
-- Selection mirrors Figma: click selects the outermost group/element, Ctrl-click
-- selects the deepest, double-click drills one level in, Shift adds to selection,
-- empty drag is a marquee. Moving is true press-drag-release with alignment
-- snapping (hold Alt to bypass, Shift to constrain to one axis).

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Util = require(FigBlox.Core.Util)
local Document = require(FigBlox.Core.Document)
local Renderer = require(FigBlox.Editor.Renderer)
local Handles = require(FigBlox.Editor.Handles)
local Snap = require(FigBlox.Editor.Snap)

local UserInputService = game:GetService("UserInputService")

local Canvas = {}
Canvas.__index = Canvas

local function keyDown(...)
	for _, k in ipairs({ ... }) do
		if UserInputService:IsKeyDown(k) then
			return true
		end
	end
	return false
end
local function shiftHeld()
	return keyDown(Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift)
end
local function ctrlHeld()
	return keyDown(Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl)
end
local function altHeld()
	return keyDown(Enum.KeyCode.LeftAlt, Enum.KeyCode.RightAlt)
end

local function rectOf(inst: Instance)
	return { x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
end

local function intersects(ax, ay, aw, ah, bx, by, bw, bh)
	return ax < bx + bw and ax + aw > bx and ay < by + bh and ay + ah > by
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

	self.hover = Create("Frame", { Name = "Hover", BackgroundTransparency = 1, Active = false, Size = UDim2.fromScale(1, 1), ZIndex = 18, Parent = self.viewport })
	self.handles = Handles.new(self.viewport, store, self.renderer)
	self.handles.canvas = self -- lets resize handles use snapping + guides
	self.marquee = Create("Frame", { Name = "Marquee", BackgroundTransparency = 1, Active = false, Size = UDim2.fromScale(1, 1), ZIndex = 24, Parent = self.viewport })
	self.guides = Create("Frame", { Name = "Guides", BackgroundTransparency = 1, Active = false, Size = UDim2.fromScale(1, 1), ZIndex = 26, Parent = self.viewport })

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

	self._lastClickT = 0
	self._lastClickPos = Vector2.new()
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

function Canvas:setZoom(zoom: number)
	self:zoomBy(zoom / self.store.view.zoom)
end

-- Zoom by a multiplicative factor around the viewport center.
function Canvas:zoomBy(factor: number)
	local vp = self.viewport.AbsoluteSize
	local a = self.viewport.AbsolutePosition
	self:zoomAt(factor, a.X + vp.X / 2, a.Y + vp.Y / 2)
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

function Canvas:_topLevelId(deepestId: string): string
	local path = Document.pathTo(self.store.document, deepestId)
	if path and path[2] then
		return path[2].id
	end
	return deepestId
end

-- Which node a normal (no-modifier) click would target, given the current
-- selection: usually the top-level group, but one level deeper after drilling.
function Canvas:_clickTarget(deepestId: string, isDouble: boolean): string
	local path = Document.pathTo(self.store.document, deepestId)
	if not path or not path[2] then
		return deepestId
	end
	if not isDouble then
		return path[2].id
	end
	local primary = self.store:primary()
	if primary then
		for i, n in ipairs(path) do
			if n.id == primary.id then
				return path[i + 1] and path[i + 1].id or n.id
			end
		end
	end
	return path[2].id
end

-- Drawing helpers --------------------------------------------------------

function Canvas:drawGuides(list)
	self.guides:ClearAllChildren()
	local vpAbs = self.viewport.AbsolutePosition
	local color = Color3.fromRGB(255, 64, 104)
	for _, g in ipairs(list) do
		local x1, y1, x2, y2 = g[1] - vpAbs.X, g[2] - vpAbs.Y, g[3] - vpAbs.X, g[4] - vpAbs.Y
		if math.abs(x1 - x2) < 0.5 then
			Create("Frame", { Position = UDim2.fromOffset(math.floor(x1), math.min(y1, y2)), Size = UDim2.new(0, 1, 0, math.abs(y2 - y1)), BackgroundColor3 = color, BorderSizePixel = 0, ZIndex = 26, Parent = self.guides })
		else
			Create("Frame", { Position = UDim2.fromOffset(math.min(x1, x2), math.floor(y1)), Size = UDim2.new(0, math.abs(x2 - x1), 0, 1), BackgroundColor3 = color, BorderSizePixel = 0, ZIndex = 26, Parent = self.guides })
		end
	end
end

function Canvas:updateHover(px: number, py: number)
	self.hover:ClearAllChildren()
	if Drag.isActive() then
		return
	end
	local hit = self:hitTest(px, py)
	if not hit then
		return
	end
	local targetId = ctrlHeld() and hit or self:_topLevelId(hit)
	if self.store:isSelected(targetId) then
		return -- already shown by the selection handles
	end
	local inst = self.renderer:getInstance(targetId)
	if inst and inst:IsA("GuiObject") then
		local pal = Theme.palette()
		local rectPos = inst.AbsolutePosition - self.viewport.AbsolutePosition
		Create("Frame", {
			Position = UDim2.fromOffset(rectPos.X, rectPos.Y),
			Size = UDim2.fromOffset(inst.AbsoluteSize.X, inst.AbsoluteSize.Y),
			BackgroundTransparency = 1,
			Active = false,
			ZIndex = 18,
			Parent = self.hover,
			Children = { Widgets.stroke(pal.accent, 1.5) },
		})
	end
end

-- Snap references: the parent and visible sibling rects (abs px).
function Canvas:_collectRefs(node)
	local refs = {}
	local _, parent = Document.find(self.store.document, node.id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
	if parentInst then
		table.insert(refs, rectOf(parentInst))
	end
	if parent then
		for _, sib in ipairs(parent.children) do
			if sib.id ~= node.id and not Document.isModifier(sib) and sib.props.Visible ~= false then
				local inst = self.renderer:getInstance(sib.id)
				if inst and inst:IsA("GuiObject") then
					table.insert(refs, rectOf(inst))
				end
			end
		end
	end
	return refs
end

-- Write a node's Position from a target absolute top-left, keeping its existing
-- pixel offsets and AnchorPoint (zoom cancels: both sides are zoomed px).
function Canvas:_setPositionAbs(id, absX, absY, absW, absH)
	local node = self.store:getNode(id)
	if not node then
		return
	end
	local _, parent = Document.find(self.store.document, id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
	local zoom = self.store.view.zoom
	local pPos = parentInst.AbsolutePosition
	local pSize = parentInst.AbsoluteSize
	local px, py = math.max(1, pSize.X), math.max(1, pSize.Y)
	local cur = node.props.Position or UDim2.new()
	local anchor = node.props.AnchorPoint or Vector2.new(0, 0)
	local psx = (absX - pPos.X - cur.X.Offset * zoom + anchor.X * absW) / px
	local psy = (absY - pPos.Y - cur.Y.Offset * zoom + anchor.Y * absH) / py
	self.store:setProp(id, "Position", UDim2.new(Util.round(psx, 4), cur.X.Offset, Util.round(psy, 4), cur.Y.Offset))
end

-- Interactions -----------------------------------------------------------

function Canvas:_beginMove(startMouse: Vector2, input: InputObject)
	local store = self.store
	local sel = store:getSelectedNodes()
	if #sel == 0 then
		return
	end
	local single = #sel == 1
	local primary = sel[1]
	local starts = {}
	for _, node in ipairs(sel) do
		local inst = self.renderer:getInstance(node.id)
		if inst then
			starts[node.id] = { x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
		end
	end
	local refs = single and self:_collectRefs(primary) or {}
	local recorded = false

	Drag.begin(input, function(pos)
		local dx = pos.X - startMouse.X
		local dy = pos.Y - startMouse.Y
		if dx == 0 and dy == 0 then
			return
		end
		if not recorded then
			store:record()
			recorded = true
		end
		if shiftHeld() then -- constrain to dominant axis
			if math.abs(dx) >= math.abs(dy) then
				dy = 0
			else
				dx = 0
			end
		end

		local guides = {}
		if single and not altHeld() then
			local s = starts[primary.id]
			if s then
				local sdx, sdy, g = Snap.move({ x = s.x + dx, y = s.y + dy, w = s.w, h = s.h }, refs)
				dx, dy = dx + sdx, dy + sdy
				guides = g
			end
		end

		for id, s in pairs(starts) do
			self:_setPositionAbs(id, s.x + dx, s.y + dy, s.w, s.h)
		end
		self:drawGuides(guides)
		self.handles:update()
	end, function()
		self:drawGuides({})
	end)
end

function Canvas:_beginMarquee(startMouse: Vector2, additive: boolean, input: InputObject)
	local store = self.store
	local original = additive and table.clone(store.selection) or {}
	if not additive then
		store:clearSelection()
	end
	local pal = Theme.palette()
	local vpAbs = self.viewport.AbsolutePosition

	Drag.begin(input, function(pos)
		local x, y = math.min(startMouse.X, pos.X), math.min(startMouse.Y, pos.Y)
		local w, h = math.abs(pos.X - startMouse.X), math.abs(pos.Y - startMouse.Y)
		self.marquee:ClearAllChildren()
		Create("Frame", {
			Position = UDim2.fromOffset(x - vpAbs.X, y - vpAbs.Y),
			Size = UDim2.fromOffset(w, h),
			BackgroundColor3 = pal.accent,
			BackgroundTransparency = 0.85,
			BorderSizePixel = 0,
			ZIndex = 24,
			Parent = self.marquee,
			Children = { Widgets.stroke(pal.accent, 1) },
		})

		local ids = table.clone(original)
		for _, child in ipairs(store.document.children) do
			if not Document.isModifier(child) and child.props.Visible ~= false and not child.locked then
				local inst = self.renderer:getInstance(child.id)
				if inst and inst:IsA("GuiObject") then
					local r = rectOf(inst)
					if intersects(x, y, w, h, r.x, r.y, r.w, r.h) and not table.find(ids, child.id) then
						table.insert(ids, child.id)
					end
				end
			end
		end
		store:setSelection(ids)
	end, function()
		self.marquee:ClearAllChildren()
	end)
end

function Canvas:_bindInput()
	local store = self.store

	self.catcher.MouseMoved:Connect(function(x, y)
		self:updateHover(x, y)
	end)
	self.catcher.MouseLeave:Connect(function()
		self.hover:ClearAllChildren()
	end)

	self.catcher.InputBegan:Connect(function(input)
		local pos = Vector2.new(input.Position.X, input.Position.Y)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			Widgets.closePopups()
			local now = os.clock()
			local isDouble = (now - self._lastClickT < 0.32) and (pos - self._lastClickPos).Magnitude < 6
			self._lastClickT = now
			self._lastClickPos = pos

			local hit = self:hitTest(pos.X, pos.Y)
			if not hit then
				self:_beginMarquee(pos, shiftHeld(), input)
				return
			end

			local target
			if ctrlHeld() then
				target = hit
			else
				target = self:_clickTarget(hit, isDouble)
			end

			if shiftHeld() then
				store:toggleSelection(target)
			elseif not store:isSelected(target) then
				store:selectOnly(target)
			end
			if store:isSelected(target) then
				self:_beginMove(pos, input)
			end
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 or input.UserInputType == Enum.UserInputType.MouseButton3 then
			local v = store.view
			local startPanX, startPanY = v.panX, v.panY
			Drag.begin(input, function(p)
				store:setView({ panX = startPanX + (p.X - pos.X), panY = startPanY + (p.Y - pos.Y) })
			end)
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
