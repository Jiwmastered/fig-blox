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
local Preview = require(FigBlox.Editor.Preview)
local Keys = require(FigBlox.UI.Keys)
local CursorHint = require(FigBlox.UI.CursorHint)

local Canvas = {}
Canvas.__index = Canvas

-- Modifier state via Keys (UserInputService:IsKeyDown doesn't see keys typed
-- into a dock widget; App feeds the widget's key events into Keys).
local shiftHeld = Keys.shift
local ctrlHeld = Keys.ctrl
local altHeld = Keys.alt
local spaceHeld = Keys.space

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
	-- Handles for resizing the artboard (canvas) itself; only shown when nothing is
	-- selected so they don't clash with the element selection handles.
	self.canvasHandles = Create("Frame", { Name = "CanvasHandles", BackgroundTransparency = 1, Active = false, Size = UDim2.fromScale(1, 1), ZIndex = 19, Parent = self.viewport })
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
			-- canvasSize lives in the document, so any document change (undo/redo,
			-- panel edits) must also re-lay-out the world/artboard, not just re-render.
			self:applyView()
			self.renderer:render(store.document)
			self.handles:update()
			self:_renderHover()
			self:_renderCanvasHandles()
			task.defer(function()
				self:_measureSizes()
			end)
		elseif tag == "view" then
			self:applyView()
		elseif tag == "selection" then
			self.handles:update()
			self:_renderHover()
			self:_renderCanvasHandles()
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
	-- Pan/zoom only moves the existing handles; reposition (cheap) instead of a full
	-- rebuild so panning with a selection stays smooth.
	self.handles:reposition()
	-- Zoom/pan changes the element's AbsolutePosition/Size, so the hover outline
	-- (drawn in widget-space offsets) must be re-laid-out too, not just the handles.
	self:_renderHover()
	-- Reposition (don't rebuild — would destroy a handle mid-drag) the canvas handles.
	if self._cvRepos then
		self._cvRepos()
	else
		self:_renderCanvasHandles()
	end
	-- The device preview lives in the world (pans/zooms for free); only its offset
	-- from the artboard needs syncing when the canvas size changes.
	if self.preview then
		self.preview:reposition()
	end
end

-- Toggle the on-canvas device preview (a device frame placed beside the artboard,
-- in the world, so it pans/zooms like any other element). Returns the new state.
function Canvas:togglePreview(): boolean
	if self.preview then
		self.preview:destroy()
		self.preview = nil
		return false
	end
	self.preview = Preview.new(self, self.store, function()
		if self.preview then
			self.preview:destroy()
			self.preview = nil
		end
	end)
	self.preview:focus()
	return true
end

function Canvas:previewOpen(): boolean
	return self.preview ~= nil
end

-- Pan/zoom so an arbitrary world-space rect is framed in the visible viewport gap.
-- A world-local point (x,y) renders at pan + (x,y)*zoom, so we solve pan to center
-- the rect. Generalizes fitView (which is this with the artboard rect).
function Canvas:focusWorldRect(x: number, y: number, w: number, h: number)
	local vp = self.viewport.AbsoluteSize
	if vp.X <= 1 or vp.Y <= 1 then
		return
	end
	local il, ir = self._insetL or 0, self._insetR or 0
	local availW = math.max(1, vp.X - il - ir)
	local margin = 64
	local zoom = Util.clamp(math.min((availW - margin) / w, (vp.Y - margin) / h), 0.05, 8)
	self.store:setView({
		zoom = zoom,
		panX = il + (availW - w * zoom) / 2 - x * zoom,
		panY = (vp.Y - h * zoom) / 2 - y * zoom,
	})
end

-- The side panels float over the canvas; insets tell fitView how much of the
-- viewport (left/right) is covered so content is centered in the visible gap.
function Canvas:setInsets(left: number, right: number)
	self._insetL = left or 0
	self._insetR = right or 0
end

function Canvas:fitView()
	local vp = self.viewport.AbsoluteSize
	local cs = self.store:getCanvasSize()
	if vp.X <= 1 or vp.Y <= 1 then
		return
	end
	local il, ir = self._insetL or 0, self._insetR or 0
	local availW = math.max(1, vp.X - il - ir)
	local margin = 48
	local zoom = math.min((availW - margin) / cs.X, (vp.Y - margin) / cs.Y)
	zoom = Util.clamp(zoom, 0.05, 8)
	self._didFit = true
	self.store:setView({
		zoom = zoom,
		panX = il + (availW - cs.X * zoom) / 2,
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
				-- For a rotated node, AbsolutePosition/Size are the un-rotated rect;
				-- rotate the test point into that local frame before the rect test.
				local tx, ty = px, py
				local rot = node.props.Rotation or 0
				if rot ~= 0 then
					local cx, cy = ap.X + asz.X / 2, ap.Y + asz.Y / 2
					local r = math.rad(-rot)
					local c, s = math.cos(r), math.sin(r)
					local ox, oy = px - cx, py - cy
					tx, ty = cx + ox * c - oy * s, cy + ox * s + oy * c
				end
				if Util.pointInRect(tx, ty, ap.X, ap.Y, asz.X, asz.Y) then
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
-- True if a widget-space x falls in a floating side-panel region. Used to ignore
-- hover/clicks that land over a panel (belt-and-suspenders for input sinking).
function Canvas:_overPanel(px: number): boolean
	local rel = px - self.viewport.AbsolutePosition.X
	local w = self.viewport.AbsoluteSize.X
	return rel < (self._insetL or 0) or rel > w - (self._insetR or 0)
end

function Canvas:updateHover(px: number, py: number)
	if Drag.isActive() or self:_overPanel(px) then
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
		local node = self.store:getNode(id)
		local rot = (node and node.props.Rotation) or 0
		-- AbsolutePosition/Size are the un-rotated rect; a centered+rotated frame
		-- lines up with how the element renders.
		local rectPos = inst.AbsolutePosition - self.viewport.AbsolutePosition
		Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(rectPos.X + inst.AbsoluteSize.X / 2, rectPos.Y + inst.AbsoluteSize.Y / 2),
			Size = UDim2.fromOffset(inst.AbsoluteSize.X, inst.AbsoluteSize.Y),
			Rotation = rot,
			BackgroundTransparency = 1,
			Active = false,
			ZIndex = 18,
			Parent = self.hover,
			Children = { Widgets.stroke(pal.accent, 1.5) },
		})
	end
end

-- Artboard (canvas) resize handles on the right edge, bottom edge and bottom-right
-- corner. Shown only when nothing is selected. Dragging changes the document's
-- canvasSize; the top-left stays fixed so the view doesn't jump.
function Canvas:_renderCanvasHandles()
	self.canvasHandles:ClearAllChildren()
	self._cvRepos = nil
	-- Shown when nothing is selected, and also when the Screen root itself is the
	-- selection — the root's "resize" IS the canvas size (its props.Size is
	-- meaningless; regular object handles would write junk straight to the artboard).
	local sel = self.store.selection
	local rootOnly = #sel == 1 and sel[1] == self.store.document.id
	if #sel > 0 and not rootOnly then
		return
	end
	local pal = Theme.palette()
	local frames = {}
	for _, kind in ipairs({ "r", "b", "br" }) do
		local hs = Theme.metrics.handleSize
		local handle = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = pal.canvasBg,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(hs, hs),
			ZIndex = 19,
			Parent = self.canvasHandles,
			Children = { Widgets.corner(2), Widgets.stroke(pal.subText, 1.5) },
		})
		table.insert(frames, { frame = handle, kind = kind })
		self:_bindCanvasResize(handle, kind)
		CursorHint.bind(handle, "resize", kind == "r" and 0 or kind == "b" and 90 or 45)
	end
	self._cvRepos = function()
		local rp = self.artboard.AbsolutePosition - self.viewport.AbsolutePosition
		local w, h = self.artboard.AbsoluteSize.X, self.artboard.AbsoluteSize.Y
		for _, f in ipairs(frames) do
			local px, py
			if f.kind == "r" then
				px, py = rp.X + w, rp.Y + h / 2
			elseif f.kind == "b" then
				px, py = rp.X + w / 2, rp.Y + h
			else
				px, py = rp.X + w, rp.Y + h
			end
			f.frame.Position = UDim2.fromOffset(px, py)
		end
	end
	self._cvRepos()
end

function Canvas:_bindCanvasResize(handle, kind: string)
	handle.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local store = self.store
		local startSize = store:getCanvasSize()
		local zoom = store.view.zoom
		local startMouse = Vector2.new(input.Position.X, input.Position.Y)
		local recorded = false
		Drag.begin(input, function(pos)
			local dx = (pos.X - startMouse.X) / zoom
			local dy = (pos.Y - startMouse.Y) / zoom
			if dx == 0 and dy == 0 then
				return
			end
			if not recorded then
				store:record() -- snapshot once on first move; the drag mutates quietly
				recorded = true
			end
			local nw = (kind ~= "b") and math.max(32, startSize.X + dx) or startSize.X
			local nh = (kind ~= "r") and math.max(32, startSize.Y + dy) or startSize.Y
			store.document.canvasSize = Vector2.new(math.floor(nw + 0.5), math.floor(nh + 0.5))
			self:applyView() -- resizes the world/artboard and repositions these handles
		end, function()
			if recorded then
				store:flush() -- persist + refresh the inspector's canvas fields
			end
		end)
	end)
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

-- Snap references: the parent and visible sibling rects (abs px), restricted to
-- those on screen. Like Figma, snapping only considers objects in the current
-- viewport ("viewsight") — this also keeps the candidate set small while panned in.
function Canvas:_collectRefs(node)
	local refs = {}
	local vpPos = self.viewport.AbsolutePosition
	local vpSize = self.viewport.AbsoluteSize
	local function onScreen(r)
		return intersects(r.x, r.y, r.w, r.h, vpPos.X, vpPos.Y, vpSize.X, vpSize.Y)
	end
	local _, parent = Document.find(self.store.document, node.id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
	if parentInst then
		local pr = rectOf(parentInst)
		if onScreen(pr) then
			table.insert(refs, pr)
		end
	end
	if parent then
		for _, sib in ipairs(parent.children) do
			if sib.id ~= node.id and not Document.isModifier(sib) and sib.props.Visible ~= false then
				local inst = self.renderer:getInstance(sib.id)
				if inst and inst:IsA("GuiObject") then
					local r = rectOf(inst)
					if onScreen(r) then
						table.insert(refs, r)
					end
				end
			end
		end
	end
	return refs
end

-- Write a node's Position from a target absolute top-left, keeping its existing
-- pixel offsets and AnchorPoint (zoom cancels: both sides are zoomed px). When
-- `live`, the value is written quietly and pushed straight to the rendered
-- instance (no document emit) so a drag doesn't reconcile the whole tree.
function Canvas:_setPositionAbs(id, absX, absY, absW, absH, live)
	local node = self.store:getNode(id)
	if not node then
		return
	end
	local _, parent = Document.find(self.store.document, id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.artboard
	local zoom = self.store.view.zoom
	local pPos = parentInst.AbsolutePosition
	local pSize = parentInst.AbsoluteSize
	local cur = node.props.Position or UDim2.new()
	local anchor = node.props.AnchorPoint or Vector2.new(0, 0)
	-- Keep the existing Position.Scale (it encodes the constraint pin: 0 = left,
	-- 1 = right, .5 = center) and put the move into the Offset, so dragging never
	-- reintroduces scale and breaks a Left/Right/Center constraint.
	local offX = (absX - pPos.X - cur.X.Scale * pSize.X + anchor.X * absW) / zoom
	local offY = (absY - pPos.Y - cur.Y.Scale * pSize.Y + anchor.Y * absH) / zoom
	local value = UDim2.new(cur.X.Scale, Util.round(offX), cur.Y.Scale, Util.round(offY))
	if live then
		node.props.Position = value
		self.renderer:applyTransform(node)
	else
		self.store:setProp(id, "Position", value)
	end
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

	-- Children of an auto-layout parent can't be moved freely — the layout owns
	-- their position. A single-node drag reorders it among its siblings instead
	-- (Figma); position writes are skipped so the drag never bakes junk offsets,
	-- and a drop outside still reparents as usual.
	local layoutChild = {}
	for _, node in ipairs(sel) do
		if store:isLayoutPositioned(node.id) then
			layoutChild[node.id] = true
		end
	end
	local reorderInLayout = single and layoutChild[primary.id] == true
	local noticed = false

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
		if next(layoutChild) and not noticed then
			noticed = true
			store:notify(reorderInLayout and "Auto layout controls position — drag to reorder, or drop into another frame"
				or "Auto layout controls position for some items — drop them into another frame to move them")
		end
		if shiftHeld() then -- constrain to dominant axis
			if math.abs(dx) >= math.abs(dy) then
				dy = 0
			else
				dx = 0
			end
		end

		local guides = {}
		if single and not reorderInLayout then
			local s = starts[primary.id]
			if s then
				local sdx, sdy, g = Snap.move({ x = s.x + dx, y = s.y + dy, w = s.w, h = s.h }, refs)
				dx, dy = dx + sdx, dy + sdy
				guides = g
			end
		end

		if reorderInLayout then
			self:_reorderInLayout(primary, startParentId, pos)
		end
		for id, s in pairs(starts) do
			if not layoutChild[id] then
				self:_setPositionAbs(id, s.x + dx, s.y + dy, s.w, s.h, true)
			end
		end
		self:drawGuides(guides)
		-- Prospective reparent target (skip the node's current parent / the artboard).
		self:_drawReparentTarget(self:_containerUnder(pos.X, pos.Y, exclude), startParentId)
		self.handles:reposition()
	end, function()
		self:drawGuides({})
		self.hover:ClearAllChildren()
		if recorded then
			self:_finishReparent(sel, lastPos, exclude, layoutChild)
			-- Re-solve each node's stored constraints from its new rect so the move
			-- doesn't drift a Scale/Center constraint into a hybrid (same undo step).
			for _, node in ipairs(sel) do
				store:reapplyConstraints(node.id)
			end
			self.store:flush() -- refresh layers + inspector after the quiet drag
		end
	end)
end

-- While dragging a child of an auto-layout parent, reorder it among its siblings
-- from the cursor position — the layout previews the new order immediately, which
-- IS the drag feedback. Mutates quietly: the move gesture recorded once at its
-- start and flushes on release, and the re-render only runs when the slot changes.
function Canvas:_reorderInLayout(node, parentId: string, pos: Vector2)
	local store = self.store
	local parent = store:getNode(parentId)
	if not parent then
		return
	end
	local listMod = store:getModifier(parentId, "UIListLayout")
	local gridMod = store:getModifier(parentId, "UIGridLayout")
	-- Main flow axis: a list flows along FillDirection; a grid fills along it and
	-- wraps on the cross axis (row-major when horizontal).
	local horizontal
	if listMod then
		horizontal = listMod.props.FillDirection == Enum.FillDirection.Horizontal
	elseif gridMod then
		horizontal = (gridMod.props.FillDirection or Enum.FillDirection.Horizontal) == Enum.FillDirection.Horizontal
	else
		return
	end

	-- The slot the cursor points at = 1 + the number of siblings it sits after.
	-- Lists compare centers on the flow axis; grids compare wrap-line first (a
	-- sibling on an earlier row is "before" regardless of its column).
	local before = 0
	local cur = 0 -- the dragged node's current position among the non-modifier reals
	local realPos = 0
	for _, sib in ipairs(parent.children) do
		if not Document.isModifier(sib) then
			realPos += 1
			if sib.id == node.id then
				cur = realPos
			else
				local inst = self.renderer:getInstance(sib.id)
				if inst and inst:IsA("GuiObject") then
					local c = inst.AbsolutePosition + inst.AbsoluteSize / 2
					local isBefore
					if gridMod then
						local crossC = horizontal and c.Y or c.X
						local crossP = horizontal and pos.Y or pos.X
						local mainC = horizontal and c.X or c.Y
						local mainP = horizontal and pos.X or pos.Y
						local half = (horizontal and inst.AbsoluteSize.Y or inst.AbsoluteSize.X) / 2
						isBefore = crossC < crossP - half
							or (math.abs(crossC - crossP) <= half and mainC < mainP)
					elseif horizontal then
						isBefore = c.X < pos.X
					else
						isBefore = c.Y < pos.Y
					end
					if isBefore then
						before += 1
					end
				end
			end
		end
	end
	local target = before + 1
	if cur == 0 or target == cur then
		return
	end

	-- Splice the node back in at the target slot (slots count the reals; modifier
	-- children keep their raw positions, same dance as Store:moveLayoutOrder).
	local rawIdx
	for i, c in ipairs(parent.children) do
		if c.id == node.id then
			rawIdx = i
			break
		end
	end
	if not rawIdx then
		return
	end
	table.remove(parent.children, rawIdx)
	local reals = {}
	for i, c in ipairs(parent.children) do
		if not Document.isModifier(c) then
			table.insert(reals, i)
		end
	end
	local insertRaw = (target <= #reals) and reals[target] or ((reals[#reals] or 0) + 1)
	table.insert(parent.children, insertRaw, node)
	self.renderer:render(store.document) -- preview the new order (drives LayoutOrder)
end

-- After a move, if the pointer is over a different container, reparent the dragged
-- nodes into it while keeping their on-screen position. Part of the same undo step
-- as the move (uses store:mutate, no extra snapshot).
function Canvas:_finishReparent(sel, lastPos: Vector2, exclude, layoutChild)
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
				local r = { x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
				-- A layout child never moved on screen during the drag (its old layout
				-- owned the position), so land it under the cursor, not where it sat.
				if layoutChild and layoutChild[node.id] then
					r.x, r.y = lastPos.X - r.w / 2, lastPos.Y - r.h / 2
				end
				preRects[node.id] = r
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

-- Report every rendered node's size (design px) to the store so Hug/AutomaticSize
-- nodes — whose stored Size is 0/min — can still be measured. Emits "measured" so
-- the inspector refreshes its size fields (read-only; no document mutation).
function Canvas:_measureSizes()
	local zoom = math.max(0.001, self.store.view.zoom)
	local changed = false
	for id, inst in pairs(self.renderer.idMap) do
		if inst:IsA("GuiObject") then
			local sz = inst.AbsoluteSize / zoom
			local prev = self.store._measured[id]
			if not prev or (prev - sz).Magnitude > 0.5 then
				changed = true
			end
			self.store:setMeasured(id, sz)
		end
	end
	if changed then
		self.store:_emit("measured")
	end
end

-- Inline text editing: overlay a focused TextBox over the node and write its Text
-- prop on blur. Matches the on-canvas size/zoom so it reads in place.
function Canvas:_beginTextEdit(id: string)
	local node = self.store:getNode(id)
	local inst = self.renderer:getInstance(id)
	if not node or not inst or not inst:IsA("GuiObject") then
		return
	end
	local pal = Theme.palette()
	local p = node.props
	local rp = inst.AbsolutePosition - self.viewport.AbsolutePosition
	-- A high-contrast editor overlay so the text being edited is clearly readable
	-- regardless of the element's own colors: solid white box, dark text, accent ring,
	-- and a minimum legible text size. Sits a little wider than the element.
	local box = Create("TextBox", {
		Text = p.Text or "",
		FontFace = p.FontFace or Theme.font.regular,
		TextSize = math.max(14, (p.TextSize or 18) * self.store.view.zoom),
		TextColor3 = Color3.fromRGB(20, 22, 26),
		TextXAlignment = p.TextXAlignment or Enum.TextXAlignment.Left,
		TextYAlignment = p.TextYAlignment or Enum.TextYAlignment.Top,
		TextWrapped = p.TextWrapped == true,
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BackgroundTransparency = 0,
		ClearTextOnFocus = false,
		MultiLine = true,
		Position = UDim2.fromOffset(rp.X - 4, rp.Y - 3),
		Size = UDim2.fromOffset(math.max(120, inst.AbsoluteSize.X) + 8, math.max(28, inst.AbsoluteSize.Y) + 6),
		ZIndex = 60,
		Parent = self.viewport,
		Children = {
			Widgets.stroke(pal.accent, 2),
			Widgets.corner(3),
			Widgets.padding({ left = 4, right = 4, top = 2, bottom = 2 }),
		},
	})
	box:CaptureFocus()
	box.FocusLost:Connect(function()
		self.store:setPropCommit(id, "Text", box.Text)
		box:Destroy()
	end)
end

-- Right-click menu on the canvas. Selects the object under the cursor (if not
-- already selected), then shows actions wired to the store. Mirrors the Layers
-- panel menu so both surfaces behave the same.
function Canvas:_openContextMenu(pos: Vector2)
	local store = self.store
	local hit = self:hitTest(pos.X, pos.Y)
	if hit then
		local target = ctrlHeld() and hit or store:peekClick(hit)
		if not store:isSelected(target) then
			store:syncContextTo(target)
			store:selectOnly(target)
		end
	else
		store:clearSelection()
	end

	local hasSel = #store.selection > 0
	local primary = store:primary()
	local items = {
		{ label = "Copy", shortcut = "Ctrl+C", enabled = hasSel, onClick = function()
			store:copySelection()
		end },
		{ label = "Cut", shortcut = "Ctrl+X", enabled = hasSel, onClick = function()
			store:cutSelection()
		end },
		{ label = "Paste", shortcut = "Ctrl+V", enabled = store:hasClipboard(), onClick = function()
			store:paste()
		end },
		{ label = "Duplicate", shortcut = "Ctrl+D", enabled = hasSel, onClick = function()
			store:duplicateSelection()
		end },
		{ divider = true },
		{ label = "Copy properties", shortcut = "Ctrl+Alt+C", enabled = hasSel, onClick = function()
			store:copyProperties()
		end },
		{ label = "Paste properties", shortcut = "Ctrl+Alt+V", enabled = store:hasPropertyClipboard() and hasSel, onClick = function()
			store:pasteProperties()
		end },
		{ divider = true },
		{ label = "Group", shortcut = "Ctrl+G", enabled = hasSel, onClick = function()
			store:groupSelection()
		end },
		{ label = "Ungroup", shortcut = "Ctrl+Shift+G", enabled = hasSel, onClick = function()
			store:ungroupSelection()
		end },
		{ label = "Bring to front", shortcut = "Ctrl+]", enabled = hasSel, onClick = function()
			if primary then
				store:bringToFront(primary.id)
			end
		end },
		{ label = "Send to back", shortcut = "Ctrl+[", enabled = hasSel, onClick = function()
			if primary then
				store:sendToBack(primary.id)
			end
		end },
		{ divider = true },
		{ label = (primary and primary.locked) and "Unlock" or "Lock", enabled = hasSel, onClick = function()
			if primary then
				store:setLocked(primary.id, not primary.locked)
			end
		end },
		{ label = (primary and primary.props.Visible == false) and "Show" or "Hide", enabled = hasSel, onClick = function()
			if primary then
				store:toggleVisible(primary.id)
			end
		end },
		{ divider = true },
		{ label = "Delete", shortcut = "Del", danger = true, enabled = hasSel, onClick = function()
			store:deleteSelection()
		end },
	}
	Widgets.contextMenu(items, pos.X, pos.Y)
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
			if self:_overPanel(pos.X) then
				return -- click landed over a floating side panel; don't touch the canvas
			end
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

			-- Double-click on a text object that can't drill any deeper (it was already
			-- selected by the first click) edits its text inline — Figma's
			-- "double-click again to edit".
			if isDouble and not ctrlHeld() and not shiftHeld() and store:isSelected(target) then
				local tn = store:getNode(target)
				if tn and (tn.className == "TextLabel" or tn.className == "TextButton" or tn.className == "TextBox") then
					store:selectOnly(target)
					self:_beginTextEdit(target)
					return
				end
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
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
			-- Right-drag pans; a right-click that doesn't move opens a context menu.
			local v = store.view
			local startPanX, startPanY = v.panX, v.panY
			local moved = false
			Drag.begin(input, function(p)
				if (p - pos).Magnitude > 3 then
					moved = true
				end
				store:setView({ panX = startPanX + (p.X - pos.X), panY = startPanY + (p.Y - pos.Y) })
			end, function()
				if not moved then
					self:_openContextMenu(pos)
				end
			end)
		elseif input.UserInputType == Enum.UserInputType.MouseButton3 then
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
	if self.preview then
		self.preview:destroy()
		self.preview = nil
	end
	if self._sub then
		self._sub:Disconnect()
	end
	self.viewport:Destroy()
end

return Canvas
