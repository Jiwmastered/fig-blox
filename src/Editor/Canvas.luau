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
local function spaceHeld()
	return keyDown(Enum.KeyCode.Space)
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
			self:_renderHover()
		elseif tag == "view" then
			self:applyView()
		elseif tag == "selection" then
			self.handles:update()
			self:_renderHover()
		elseif tag == "hover" then
			self:_renderHover()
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

-- Compute the node a click would select under (px,py) and publish it as the
-- store hover; the actual highlight is drawn by _renderHover (so hovering a row
-- in the Layers panel highlights here too, and vice-versa).
function Canvas:updateHover(px: number, py: number)
	if Drag.isActive() then
		self.store:setHover(nil)
		return
	end
	local hit = self:hitTest(px, py)
	if not hit then
		self.store:setHover(nil)
		return
	end
	local targetId = ctrlHeld() and hit or self.store:peekClick(hit)
	self.store:setHover(targetId)
end

function Canvas:_renderHover()
	self.hover:ClearAllChildren()
	local id = self.store.hovered
	if not id or self.store:isSelected(id) then
		return -- nothing, or already shown by the selection handles
	end
	local inst = self.renderer:getInstance(id)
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

-- Deepest container (canHaveChildren) whose rect holds the point, skipping any id
-- in `exclude` (the dragged subtree). Falls back to the root/artboard. Used for
-- drag-to-reparent.
function Canvas:_containerUnder(px: number, py: number, exclude: { [string]: boolean }): string
	local idMap = self.renderer.idMap
	local root = self.store.document
	local found: string? = nil
	local function rec(node, visible: boolean)
		if exclude[node.id] then
			return
		end
		local nodeVisible = visible and (node == root or node.props.Visible ~= false)
		if not nodeVisible then
			return
		end
		for i = #node.children, 1, -1 do
			rec(node.children[i], nodeVisible)
			if found then
				return
			end
		end
		if Document.canHaveChildren(node) and not node.locked then
			local inst = idMap[node.id]
			if inst and inst:IsA("GuiObject") then
				local ap, asz = inst.AbsolutePosition, inst.AbsoluteSize
				if Util.pointInRect(px, py, ap.X, ap.Y, asz.X, asz.Y) then
					found = node.id
				end
			end
		end
	end
	rec(root, true)
	return found or root.id
end

function Canvas:_drawReparentTarget(targetId: string?, skipParentId: string?)
	self.hover:ClearAllChildren()
	if not targetId or targetId == self.store.document.id or targetId == skipParentId then
		return
	end
	local inst = self.renderer:getInstance(targetId)
	if inst and inst:IsA("GuiObject") then
		local pal = Theme.palette()
		local rp = inst.AbsolutePosition - self.viewport.AbsolutePosition
		Create("Frame", {
			Position = UDim2.fromOffset(rp.X, rp.Y),
			Size = UDim2.fromOffset(inst.AbsoluteSize.X, inst.AbsoluteSize.Y),
			BackgroundColor3 = pal.accent,
			BackgroundTransparency = 0.92,
			BorderSizePixel = 0,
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
	-- Alt-drag duplicates: clone in place and drag the copies (Figma). The clone's
	-- snapshot covers the whole gesture, so the move loop must not record again.
	local recordedByDuplicate = false
	if altHeld() then
		store:duplicateInPlace()
		sel = store:getSelectedNodes()
		recordedByDuplicate = true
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
	local recorded = recordedByDuplicate

	-- Exclude every dragged subtree from reparent hit-testing.
	local exclude = {}
	for _, node in ipairs(sel) do
		for id in pairs(Document.descendantIdSet(node)) do
			exclude[id] = true
		end
	end
	local _, startParent = Document.find(store.document, primary.id)
	local startParentId = startParent and startParent.id or store.document.id
	local lastPos = startMouse

	Drag.begin(input, function(pos)
		lastPos = pos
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
		if single then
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
		-- Prospective reparent target (skip the node's current parent / the artboard).
		self:_drawReparentTarget(self:_containerUnder(pos.X, pos.Y, exclude), startParentId)
		self.handles:update()
	end, function()
		self:drawGuides({})
		self.hover:ClearAllChildren()
		if recorded then
			self:_finishReparent(sel, lastPos, exclude)
		end
	end)
end

-- After a move, if the pointer is over a different container, reparent the dragged
-- nodes into it while keeping their on-screen position. Part of the same undo step
-- as the move (uses store:mutate, no extra snapshot).
function Canvas:_finishReparent(sel, lastPos: Vector2, exclude)
	local store = self.store
	local targetId = self:_containerUnder(lastPos.X, lastPos.Y, exclude)
	local targetNode = store:getNode(targetId)
	if not targetNode or not Document.canHaveChildren(targetNode) then
		return
	end
	local toMove, preRects = {}, {}
	for _, node in ipairs(sel) do
		local _, parent = Document.find(store.document, node.id)
		if parent and parent.id ~= targetId and not Document.isAncestor(store.document, node.id, targetId) then
			local inst = self.renderer:getInstance(node.id)
			if inst then
				preRects[node.id] = { x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
				table.insert(toMove, node.id)
			end
		end
	end
	if #toMove == 0 then
		return
	end
	store:mutate(function(doc)
		for _, id in ipairs(toMove) do
			local n = Document.removeById(doc, id)
			if n then
				Document.insert(targetNode, n)
			end
		end
	end)
	store.expanded[targetId] = true
	store:syncContextTo(toMove[1])
	-- Preserve on-screen position AND size (scale is relative to the new parent).
	for id, r in pairs(preRects) do
		local node = store:getNode(id)
		local _, parent = Document.find(store.document, id)
		local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
		if node and parentInst then
			self.handles:_applyRect(node, parentInst, r.x, r.y, r.w, r.h)
		end
	end
end

-- Rubber-band selection. Candidates are the direct children of `scopeNode` (the
-- frame you've entered), or the top-level items when scopeNode is nil. This mirrors
-- the click model: marquee selects siblings at the current depth, like Figma.
-- Draw-to-create: press-drag on the canvas to size a new node of `kind` under the
-- container the drag started in; a click (no drag) drops a default-sized node.
-- Reverts to the Move tool afterwards (Figma default).
function Canvas:_beginDraw(kind: string, startMouse: Vector2, input: InputObject)
	local store = self.store
	local pal = Theme.palette()
	local vpAbs = self.viewport.AbsolutePosition
	local parentId = self:_containerUnder(startMouse.X, startMouse.Y, {})
	local lastPos = startMouse
	local dragged = false

	Drag.begin(input, function(pos)
		lastPos = pos
		if (pos - startMouse).Magnitude >= 3 then
			dragged = true
		end
		local x, y = math.min(startMouse.X, pos.X), math.min(startMouse.Y, pos.Y)
		local w, h = math.abs(pos.X - startMouse.X), math.abs(pos.Y - startMouse.Y)
		self.marquee:ClearAllChildren()
		Create("Frame", {
			Position = UDim2.fromOffset(x - vpAbs.X, y - vpAbs.Y),
			Size = UDim2.fromOffset(w, h),
			BackgroundColor3 = pal.accent,
			BackgroundTransparency = 0.8,
			BorderSizePixel = 0,
			ZIndex = 24,
			Parent = self.marquee,
			Children = { Widgets.stroke(pal.accent, 1) },
		})
	end, function()
		self.marquee:ClearAllChildren()
		local node = store:insertNode(kind, parentId)
		if node and dragged then
			local x, y = math.min(startMouse.X, lastPos.X), math.min(startMouse.Y, lastPos.Y)
			local w, h = math.abs(lastPos.X - startMouse.X), math.abs(lastPos.Y - startMouse.Y)
			if w > 2 and h > 2 then
				local parentInst = self.renderer:getInstance(parentId) or self.artboard
				self.handles:_applyRect(node, parentInst, x, y, w, h)
			end
		end
		store:setTool("move")
	end)
end

function Canvas:_beginMarquee(startMouse: Vector2, additive: boolean, input: InputObject, scopeNode)
	local store = self.store
	local contextNode
	if scopeNode then
		contextNode = scopeNode
		if not additive then
			store:setSelection({}) -- clear without leaving the frame's context
		end
	else
		if not additive then
			store:clearSelection() -- empty canvas: also exit to the root scope
		end
		contextNode = store.document
	end
	local original = additive and table.clone(store.selection) or {}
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
		for _, child in ipairs(contextNode.children) do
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
		self.store:setHover(nil)
	end)

	self.catcher.InputBegan:Connect(function(input)
		local pos = Vector2.new(input.Position.X, input.Position.Y)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			Widgets.closePopups()
			-- Space or Hand tool + left-drag pans (like the middle-mouse pan).
			if spaceHeld() or store.tool == "hand" then
				local v = store.view
				local startPanX, startPanY = v.panX, v.panY
				Drag.begin(input, function(p)
					store:setView({ panX = startPanX + (p.X - pos.X), panY = startPanY + (p.Y - pos.Y) })
				end)
				return
			end
			-- A shape tool is armed: draw-to-create instead of select.
			if store.tool ~= "move" then
				self:_beginDraw(store.tool, pos, input)
				return
			end
			local now = os.clock()
			local isDouble = (now - self._lastClickT < 0.32) and (pos - self._lastClickPos).Magnitude < 6
			self._lastClickT = now
			self._lastClickPos = pos

			local hit = self:hitTest(pos.X, pos.Y)
			if not hit then
				-- Empty canvas: marquee (clearSelection inside also resets context).
				self:_beginMarquee(pos, shiftHeld(), input)
				return
			end

			local target
			if ctrlHeld() then
				target = hit -- deepest node
				store:syncContextTo(target) -- keep clicking at this depth afterwards
			else
				target = store:resolveClick(hit, { double = isDouble })
			end

			-- Clicking the empty background of the frame you're already inside starts
			-- a marquee scoped to that frame's children (Figma behavior).
			if not ctrlHeld() and not isDouble and target == store.context and target ~= store.document.id then
				local scope = store:getNode(store.context)
				self:_beginMarquee(pos, shiftHeld(), input, scope)
				return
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
