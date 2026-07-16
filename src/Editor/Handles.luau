-- Handles: the selection outline + 8 resize handles drawn over the canvas.
--
-- All math is done in widget-space absolute pixels (which already include pan &
-- zoom) and converted back into the node's scale-based UDim2, preserving the
-- node's existing pixel offsets and AnchorPoint. Because both the measured
-- pixels and the parent's AbsoluteSize include zoom, the zoom factor cancels.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local Util = require(FigBlox.Core.Util)
local Document = require(FigBlox.Core.Document)
local Snap = require(FigBlox.Editor.Snap)
local Keys = require(FigBlox.UI.Keys)
local CursorHint = require(FigBlox.UI.CursorHint)

-- Modifier state via Keys (IsKeyDown doesn't see keys typed into a dock widget).
local altHeld = Keys.alt
local shiftHeld = Keys.shift

local Handles = {}
Handles.__index = Handles

-- handle id -> { anchor = {x,y}, edges = {left,top,right,bottom} }
local SPECS = {
	{ a = Vector2.new(0, 0), l = true, t = true },
	{ a = Vector2.new(0.5, 0), t = true },
	{ a = Vector2.new(1, 0), r = true, t = true },
	{ a = Vector2.new(1, 0.5), r = true },
	{ a = Vector2.new(1, 1), r = true, b = true },
	{ a = Vector2.new(0.5, 1), b = true },
	{ a = Vector2.new(0, 1), l = true, b = true },
	{ a = Vector2.new(0, 0.5), l = true },
}

function Handles.new(viewport: Frame, store, renderer)
	local self = setmetatable({
		viewport = viewport,
		store = store,
		renderer = renderer,
	}, Handles)

	self.layer = Create("Frame", {
		Name = "Handles",
		BackgroundTransparency = 1,
		Active = false,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 20,
		Parent = viewport,
	})
	return self
end

local function outline(parent, posX, posY, sizeX, sizeY, color, thickness, zIndex)
	return Create("Frame", {
		Position = UDim2.fromOffset(posX, posY),
		Size = UDim2.fromOffset(sizeX, sizeY),
		BackgroundTransparency = 1,
		Active = false,
		ZIndex = zIndex or 20,
		Parent = parent,
		Children = { Widgets.stroke(color, thickness or 1.5) },
	})
end

-- An outline centered at (cx,cy) and rotated `rot` degrees. AbsolutePosition/Size
-- report the *un-rotated* rect, so a centered frame with Rotation applied lines up
-- exactly with how the element renders. (rot = 0 ⇒ same as outline().)
local function outlineCentered(parent, cx, cy, w, h, rot, color, thickness, zIndex)
	return Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(cx, cy),
		Size = UDim2.fromOffset(w, h),
		Rotation = rot or 0,
		BackgroundTransparency = 1,
		Active = false,
		ZIndex = zIndex or 20,
		Parent = parent,
		Children = { Widgets.stroke(color, thickness or 1.5) },
	})
end

-- Rotate a local point (lx,ly) by `rot` degrees and offset from a center.
local function rotateAbout(cx, cy, lx, ly, rot)
	local r = math.rad(rot)
	local c, s = math.cos(r), math.sin(r)
	return cx + lx * c - ly * s, cy + lx * s + ly * c
end

-- Display names for Store:dimensionMode values (the constraint tip).
local MODE_LABEL = { fixed = "Fixed", hug = "Hug", fill = "Fill", scale = "Scale" }

-- A small centered pill for the tips under the selection (dims / constraints).
-- Fixed height so the stack can be laid out without waiting for AutomaticSize.
local PILL_H = 17
local function pill(parent, bg, fg, font)
	local frame = Create("Frame", {
		BackgroundColor3 = bg,
		AnchorPoint = Vector2.new(0.5, 0),
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, PILL_H),
		Active = false,
		ZIndex = 23,
		Parent = parent,
		Children = { Widgets.corner(3), Widgets.padding({ left = 6, right = 6 }) },
	})
	local label = Create("TextLabel", {
		BackgroundTransparency = 1,
		FontFace = font or Theme.font.medium,
		TextSize = 11,
		TextColor3 = fg,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, PILL_H),
		Active = false,
		ZIndex = 23,
		Parent = frame,
	})
	return frame, label
end

-- Convert a desired widget-space absolute rect into the node's Position/Size,
-- keeping existing offsets and anchor. When `live`, writes quietly and pushes the
-- transform straight to the rendered instance (no document emit) so a resize
-- gesture doesn't reconcile the whole tree every frame.
function Handles:_applyRect(node, parentInst: Instance, absX, absY, absW, absH, live)
	local zoom = self.store.view.zoom
	local pPos = parentInst.AbsolutePosition
	local pSize = parentInst.AbsoluteSize
	local px = math.max(1, pSize.X)
	local py = math.max(1, pSize.Y)

	local curPos = node.props.Position or UDim2.new()
	local curSize = node.props.Size or UDim2.new()
	local anchor = node.props.AnchorPoint or Vector2.new(0, 0)

	-- Offset-primary: keep whatever Scale a constraint set (0 by default, 1 for a
	-- Right/stretch pin, etc.) and put the change into the Offset, so resizing /
	-- drawing / reparenting never reintroduces scale and breaks a constraint.
	local sizeOffX = (absW - curSize.X.Scale * px) / zoom
	local sizeOffY = (absH - curSize.Y.Scale * py) / zoom
	local posOffX = (absX - pPos.X - curPos.X.Scale * px + anchor.X * absW) / zoom
	local posOffY = (absY - pPos.Y - curPos.Y.Scale * py + anchor.Y * absH) / zoom

	local sizeUDim = UDim2.new(curSize.X.Scale, Util.round(sizeOffX), curSize.Y.Scale, Util.round(sizeOffY))
	local posUDim = UDim2.new(curPos.X.Scale, Util.round(posOffX), curPos.Y.Scale, Util.round(posOffY))
	if live then
		node.props.Size = sizeUDim
		node.props.Position = posUDim
		self.renderer:applyTransform(node)
	else
		self.store:setProp(node.id, "Size", sizeUDim)
		self.store:setProp(node.id, "Position", posUDim)
	end
end

-- Build the 8 resize handles and wire their drag behavior. Returns a list of
-- { frame, spec } so the caller's reposition closure can place them each frame
-- (positions track the live instance rect; no rebuild during a drag).
function Handles:_buildResizeHandles(node, inst: Instance, pal)
	local gi = inst :: GuiObject
	local _, parent = Document.find(self.store.document, node.id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.renderer.artboard
	local hs = Theme.metrics.handleSize
	local handles = {}

	for _, spec in ipairs(SPECS) do
		local handle = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = Color3.new(1, 1, 1),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(hs, hs),
			ZIndex = 22,
			Parent = self.layer,
			Children = { Widgets.corner(2), Widgets.stroke(pal.accent, 1.5) },
		})
		table.insert(handles, { frame = handle, spec = spec })
		-- Resize cursor aimed along the handle's pull direction (plus the node's
		-- own rotation so a rotated element's edge handles still read correctly).
		CursorHint.bind(handle, "resize",
			math.deg(math.atan2(spec.a.Y - 0.5, spec.a.X - 0.5)) + (node.props.Rotation or 0))

		handle.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
				return
			end
			local startMouse = Vector2.new(input.Position.X, input.Position.Y)
			local startX = gi.AbsolutePosition.X
			local startY = gi.AbsolutePosition.Y
			local startW = gi.AbsoluteSize.X
			local startH = gi.AbsoluteSize.Y
			local recorded = false
			local rot = node.props.Rotation or 0
			local rad = math.rad(rot)
			local cosT, sinT = math.cos(rad), math.sin(rad)

			Drag.begin(input, function(pos)
				-- Project the screen drag into the element's local axes so a rotated
				-- element resizes along its own edges (no-op when rot = 0).
				local sdx = pos.X - startMouse.X
				local sdy = pos.Y - startMouse.Y
				local dx = sdx * cosT + sdy * sinT
				local dy = -sdx * sinT + sdy * cosT
				if dx == 0 and dy == 0 then
					return
				end
				if not recorded then
					self.store:record()
					recorded = true
					-- Figma: dragging a handle turns a Hug/Fill axis Fixed so the explicit
					-- drag size doesn't fight AutomaticSize / flex. Clear the dragged axes,
					-- and tell the user their action overrode the sizing rule. ("Scale" is
					-- restored by reapplyConstraints on release, so it isn't announced.)
					local clearX = (spec.l or spec.r) == true
					local clearY = (spec.t or spec.b) == true
					local msgs = {}
					local function noteAxis(ax: string, name: string)
						local m = self.store:dimensionMode(node.id, ax)
						if m == "hug" or m == "fill" then
							table.insert(msgs, name .. " " .. MODE_LABEL[m] .. " → Fixed")
						end
					end
					if clearX then
						noteAxis("x", "Width")
					end
					if clearY then
						noteAxis("y", "Height")
					end
					if #msgs > 0 then
						self.store:notify(table.concat(msgs, " · "))
					end
					local zoom = math.max(0.001, self.store.view.zoom)
					self.store:setAxesFixedQuiet(node.id, clearX, clearY, Vector2.new(startW / zoom, startH / zoom))
					if clearX or clearY then
						gi.AutomaticSize = node.props.AutomaticSize or Enum.AutomaticSize.None
					end
				end
				local nx, ny, nw, nh = startX, startY, startW, startH
				if spec.l then
					nx = startX + dx
					nw = startW - dx
				end
				if spec.r then
					nw = startW + dx
				end
				if spec.t then
					ny = startY + dy
					nh = startH - dy
				end
				if spec.b then
					nh = startH + dy
				end

				-- Shift = lock aspect ratio (anchor the opposite edge / cross-axis center).
				if shiftHeld() then
					local r0 = startW / math.max(1, startH)
					local corner = (spec.l or spec.r) and (spec.t or spec.b)
					if corner then
						if math.abs(nw - startW) / startW >= math.abs(nh - startH) / startH then
							nh = nw / r0
						else
							nw = nh * r0
						end
						nx = spec.l and (startX + startW - nw) or startX
						ny = spec.t and (startY + startH - nh) or startY
					elseif spec.l or spec.r then
						nh = nw / r0
						nx = spec.l and (startX + startW - nw) or startX
						ny = startY + (startH - nh) / 2
					else
						nw = nh * r0
						ny = spec.t and (startY + startH - nh) or startY
						nx = startX + (startW - nw) / 2
					end
				end

				-- Alt = resize symmetrically from the center (double the size change).
				if altHeld() then
					local cx, cy = startX + startW / 2, startY + startH / 2
					nw = startW + 2 * (nw - startW)
					nh = startH + 2 * (nh - startH)
					nx = cx - nw / 2
					ny = cy - nh / 2
				end

				-- Snap the moving edges to siblings / parent (off while modifying ratio,
				-- resizing from center, or rotated — those don't map to screen axes).
				local guides = {}
				if self.canvas and not altHeld() and not shiftHeld() and rot == 0 then
					local refs = self.canvas:_collectRefs(node)
					if spec.l then
						local s, g = Snap.edge(nx, refs, "x", ny, ny + nh)
						nw, nx = nw + (nx - s), s
						if g then table.insert(guides, g) end
					elseif spec.r then
						local s, g = Snap.edge(nx + nw, refs, "x", ny, ny + nh)
						nw = s - nx
						if g then table.insert(guides, g) end
					end
					if spec.t then
						local s, g = Snap.edge(ny, refs, "y", nx, nx + nw)
						nh, ny = nh + (ny - s), s
						if g then table.insert(guides, g) end
					elseif spec.b then
						local s, g = Snap.edge(ny + nh, refs, "y", nx, nx + nw)
						nh = s - ny
						if g then table.insert(guides, g) end
					end
				end

				if nw < 2 then
					nw = 2
				end
				if nh < 2 then
					nh = 2
				end

				-- Rotated: Roblox rotates about the CENTER, so keeping the un-rotated
				-- top-left fixed (the nx/ny math above) visibly shifts the object.
				-- Re-derive the top-left from the point that must stay pinned in world
				-- space — the edge/corner opposite the drag (the center under Alt).
				if rot ~= 0 then
					local fx = altHeld() and 0 or (spec.l and 0.5 or (spec.r and -0.5 or 0))
					local fy = altHeld() and 0 or (spec.t and 0.5 or (spec.b and -0.5 or 0))
					local dxc = fx * (startW - nw)
					local dyc = fy * (startH - nh)
					local cx = (startX + startW / 2) + dxc * cosT - dyc * sinT
					local cy = (startY + startH / 2) + dxc * sinT + dyc * cosT
					nx, ny = cx - nw / 2, cy - nh / 2
				end
				self:_applyRect(node, parentInst, nx, ny, nw, nh, true)
				if self.canvas then
					self.canvas:drawGuides(guides)
				end
				self:reposition()
			end, function()
				if self.canvas then
					self.canvas:drawGuides({})
				end
				if recorded then
					-- Keep the node's stored constraint modes true to its new rect
					-- (same undo step as the resize).
					self.store:reapplyConstraints(node.id)
				end
				self.store:flush() -- refresh panels after the quiet resize
			end)
		end)
	end
	return handles
end

-- Scale every selected node's rect by the same factor the group box is being
-- resized by (Figma multi-select transform). `items` carries each node's start
-- rect + parent instance; `b` is the group box at drag start.
-- Returns a list of { frame, spec } for the group AABB; the caller's reposition
-- closure positions them each frame from the live union rect.
function Handles:_buildGroupResizeHandles(sel, pal)
	local groupHandles = {}
	for _, spec in ipairs(SPECS) do
		local handle = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = Color3.new(1, 1, 1),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(Theme.metrics.handleSize, Theme.metrics.handleSize),
			ZIndex = 22,
			Parent = self.layer,
			Children = { Widgets.corner(2), Widgets.stroke(pal.accent, 1.5) },
		})
		table.insert(groupHandles, { frame = handle, spec = spec })
		CursorHint.bind(handle, "resize", math.deg(math.atan2(spec.a.Y - 0.5, spec.a.X - 0.5)))

		handle.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
				return
			end
			local startMouse = Vector2.new(input.Position.X, input.Position.Y)
			local items = {}
			local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
			for _, node in ipairs(sel) do
				local inst = self.renderer:getInstance(node.id)
				if inst and inst:IsA("GuiObject") then
					local _, parent = Document.find(self.store.document, node.id)
					local parentInst = parent and self.renderer:getInstance(parent.id) or self.renderer.artboard
					local r = { node = node, parentInst = parentInst, x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
					table.insert(items, r)
					minX, minY = math.min(minX, r.x), math.min(minY, r.y)
					maxX, maxY = math.max(maxX, r.x + r.w), math.max(maxY, r.y + r.h)
				end
			end
			local b = { x = minX, y = minY, w = math.max(1, maxX - minX), h = math.max(1, maxY - minY) }
			local recorded = false

			Drag.begin(input, function(pos)
				local dx = pos.X - startMouse.X
				local dy = pos.Y - startMouse.Y
				if dx == 0 and dy == 0 then
					return
				end
				if not recorded then
					self.store:record()
					recorded = true
				end
				local nx, ny, nw, nh = b.x, b.y, b.w, b.h
				if spec.l then
					nx, nw = b.x + dx, b.w - dx
				end
				if spec.r then
					nw = b.w + dx
				end
				if spec.t then
					ny, nh = b.y + dy, b.h - dy
				end
				if spec.b then
					nh = b.h + dy
				end
				nw = math.max(2, nw)
				nh = math.max(2, nh)
				local sx, sy = nw / b.w, nh / b.h
				for _, it in ipairs(items) do
					self:_applyRect(it.node, it.parentInst, nx + (it.x - b.x) * sx, ny + (it.y - b.y) * sy, it.w * sx, it.h * sy, true)
				end
				self:reposition()
			end, function()
				if recorded then
					for _, it in ipairs(items) do
						self.store:reapplyConstraints(it.node.id)
					end
				end
				self.store:flush() -- refresh panels after the quiet group resize
			end)
		end)
	end
	return groupHandles
end

-- A round handle above the selection that rotates the node about its center.
-- Shift snaps to 15°. (Resize of rotated nodes stays AABB-based for now.)
function Handles:_buildRotateHandle(node, inst: Instance, pal)
	local gi = inst :: GuiObject
	local handle = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.accent,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(Theme.metrics.handleSize, Theme.metrics.handleSize),
		ZIndex = 22,
		Parent = self.layer,
		Children = { Widgets.corner(99), Widgets.stroke(Color3.new(1, 1, 1), 1.5) },
	})
	CursorHint.bind(handle, "rotate")

	handle.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local center = gi.AbsolutePosition + gi.AbsoluteSize / 2
		local startMouse = Vector2.new(input.Position.X, input.Position.Y)
		local startAngle = math.atan2(startMouse.Y - center.Y, startMouse.X - center.X)
		local rot0 = node.props.Rotation or 0
		local recorded = false
		Drag.begin(input, function(pos)
			if not recorded then
				self.store:record()
				recorded = true
			end
			local ang = math.atan2(pos.Y - center.Y, pos.X - center.X)
			local deg = rot0 + math.deg(ang - startAngle)
			if shiftHeld() then
				deg = math.floor(deg / 15 + 0.5) * 15
			end
			node.props.Rotation = deg
			self.renderer:applyTransform(node)
			self:reposition()
		end, function()
			self.store:flush() -- refresh panels after the quiet rotate
		end)
	end)
	return handle
end

-- A small diamond inset from the top-left corner that drags the UICorner radius.
-- Updates the rendered UICorner directly during the drag (no per-frame re-render).
function Handles:_buildCornerHandle(node, inst: Instance, cornerMod)
	local gi = inst :: GuiObject
	local pal = Theme.palette()
	local handle = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.accent,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Size = UDim2.fromOffset(8, 8),
		Rotation = 45,
		ZIndex = 23,
		Parent = self.layer,
		Children = { Widgets.corner(1), Widgets.stroke(Color3.new(1, 1, 1), 1.5) },
	})
	CursorHint.bind(handle, "scrub", 45)
	handle.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local store = self.store
		local zoom = math.max(0.001, store.view.zoom)
		local corner = gi.AbsolutePosition -- top-left (un-rotated)
		local maxR = math.min(gi.AbsoluteSize.X, gi.AbsoluteSize.Y) / (2 * zoom)
		local cornerInst = self.renderer:getInstance(cornerMod.id)
		local recorded = false
		Drag.begin(input, function(pos)
			if not recorded then
				store:record()
				recorded = true
			end
			local dx = (pos.X - corner.X) / zoom
			local dy = (pos.Y - corner.Y) / zoom
			local radius = math.clamp((dx + dy) / 2, 0, maxR)
			local ud = UDim.new(0, math.floor(radius + 0.5))
			cornerMod.props.CornerRadius = ud
			if cornerInst then
				(cornerInst :: any).CornerRadius = ud
			end
			self:reposition()
		end, function()
			store:flush()
		end)
	end)
	return handle
end

function Handles:update()
	self.layer:ClearAllChildren()
	CursorHint.hide() -- a hovered handle may have just been destroyed (no MouseLeave)
	self._repos = nil -- the old closure references now-destroyed frames
	local store = self.store
	local sel = {}
	for _, node in ipairs(store:getSelectedNodes()) do
		-- The Screen root gets no transform handles: its size IS the canvas size,
		-- which the Canvas's own artboard handles (and the Design panel) drive.
		if node ~= store.document then
			table.insert(sel, node)
		end
	end
	if #sel == 0 then
		return
	end
	local pal = Theme.palette()

	-- Gather visible rects; bail if none rendered yet.
	local rects = {}
	local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
	for _, node in ipairs(sel) do
		local inst = self.renderer:getInstance(node.id)
		if inst and inst:IsA("GuiObject") then
			local r = { x = inst.AbsolutePosition.X, y = inst.AbsolutePosition.Y, w = inst.AbsoluteSize.X, h = inst.AbsoluteSize.Y }
			rects[node.id] = { node = node, inst = inst, r = r }
			minX, minY = math.min(minX, r.x), math.min(minY, r.y)
			maxX, maxY = math.max(maxX, r.x + r.w), math.max(maxY, r.y + r.h)
		end
	end
	if next(rects) == nil then
		return
	end

	if #sel == 1 then
		local entry = rects[sel[1].id]
		if entry then
			local node, gi = entry.node, entry.inst :: GuiObject
			local outlineFrame = outlineCentered(self.layer, 0, 0, 1, 1, 0, pal.accent, 1.5, 21)
			local handles = self:_buildResizeHandles(node, gi, pal)
			local rotateHandle = self:_buildRotateHandle(node, gi, pal)
			-- Corner-radius handle, only when the node already has a UICorner (the
			-- inspector's corner field creates it). Dragging it adjusts the radius.
			local cornerMod
			for _, c in ipairs(node.children) do
				if c.className == "UICorner" then
					cornerMod = c
					break
				end
			end
			local cornerHandle = cornerMod and self:_buildCornerHandle(node, gi, cornerMod) or nil
			-- Constraint tip under the selection frame: the absolute dims ("400 × 500",
			-- design px) and the per-axis sizing modes ("W Fixed · H Hug"), stacked and
			-- centered so they read as one badge and never overlap the resize handles.
			local sizePill, sizeLabel = pill(self.layer, pal.accent, pal.accentText, Theme.font.medium)
			local modePill, modeLabel = pill(self.layer, pal.panelBg, pal.subText, Theme.font.regular)
			-- Reposition everything from the live instance rect + rotation each frame
			-- (no destroy/rebuild during a drag — the source of the old lag).
			self._repos = function()
				local vp = self.viewport.AbsolutePosition
				local rp = gi.AbsolutePosition - vp
				local sz = gi.AbsoluteSize
				local cx, cy = rp.X + sz.X / 2, rp.Y + sz.Y / 2
				local rot = node.props.Rotation or 0
				outlineFrame.Position = UDim2.fromOffset(cx, cy)
				outlineFrame.Size = UDim2.fromOffset(sz.X, sz.Y)
				outlineFrame.Rotation = rot
				for _, h in ipairs(handles) do
					local hx, hy = rotateAbout(cx, cy, (h.spec.a.X - 0.5) * sz.X, (h.spec.a.Y - 0.5) * sz.Y, rot)
					h.frame.Position = UDim2.fromOffset(hx, hy)
					h.frame.Rotation = rot
				end
				-- Tips sit under the rotated AABB's bottom edge; text tracks the live
				-- rect so the dims update during a resize drag (design px, zoom removed).
				local rad = math.rad(rot)
				local halfH = (math.abs(sz.X * math.sin(rad)) + math.abs(sz.Y * math.cos(rad))) / 2
				local zoom = math.max(0.001, self.store.view.zoom)
				sizeLabel.Text = Util.fmt(Util.round(sz.X / zoom, 1)) .. " × " .. Util.fmt(Util.round(sz.Y / zoom, 1))
				sizePill.Position = UDim2.fromOffset(cx, cy + halfH + 8)
				local mx = MODE_LABEL[self.store:dimensionMode(node.id, "x")] or "Fixed"
				local my = MODE_LABEL[self.store:dimensionMode(node.id, "y")] or "Fixed"
				modeLabel.Text = ("W %s · H %s"):format(mx, my)
				modePill.Position = UDim2.fromOffset(cx, cy + halfH + 8 + PILL_H + 3)
				local rhx, rhy = rotateAbout(cx, cy, 0, -(sz.Y / 2 + 18), rot)
				rotateHandle.Position = UDim2.fromOffset(rhx, rhy)
				if cornerHandle and cornerMod then
					local r = cornerMod.props.CornerRadius
					local radPx = (typeof(r) == "UDim" and r.Offset or 0) * self.store.view.zoom
					radPx = math.clamp(radPx, 0, math.min(sz.X, sz.Y) / 2)
					-- Keep the diamond a touch inboard of the corner resize handle even at
					-- radius 0, so the two don't sit on top of each other (start ~14px in).
					local inset = math.max(radPx, 14)
					inset = math.min(inset, math.min(sz.X, sz.Y) / 2)
					local chx, chy = rotateAbout(cx, cy, -sz.X / 2 + inset, -sz.Y / 2 + inset, rot)
					cornerHandle.Position = UDim2.fromOffset(chx, chy)
					cornerHandle.Rotation = rot + 45
				end
			end
			self._repos()
		end
		return
	end

	-- Multi-select: thin per-node outlines + one group box with handles.
	local perNode = {}
	for _, entry in pairs(rects) do
		local f = outline(self.layer, 0, 0, 1, 1, pal.accent, 1, 21)
		table.insert(perNode, { frame = f, inst = entry.inst :: GuiObject })
	end
	local boxFrame = outline(self.layer, 0, 0, 1, 1, pal.accent, 1.5, 21)
	local groupHandles = self:_buildGroupResizeHandles(sel, pal)
	local sizePill, sizeLabel = pill(self.layer, pal.accent, pal.accentText, Theme.font.medium)
	self._repos = function()
		local vp = self.viewport.AbsolutePosition
		local mnX, mnY, mxX, mxY = math.huge, math.huge, -math.huge, -math.huge
		for _, pn in ipairs(perNode) do
			local ap, asz = pn.inst.AbsolutePosition, pn.inst.AbsoluteSize
			pn.frame.Position = UDim2.fromOffset(ap.X - vp.X, ap.Y - vp.Y)
			pn.frame.Size = UDim2.fromOffset(asz.X, asz.Y)
			mnX, mnY = math.min(mnX, ap.X), math.min(mnY, ap.Y)
			mxX, mxY = math.max(mxX, ap.X + asz.X), math.max(mxY, ap.Y + asz.Y)
		end
		local bw, bh = mxX - mnX, mxY - mnY
		boxFrame.Position = UDim2.fromOffset(mnX - vp.X, mnY - vp.Y)
		boxFrame.Size = UDim2.fromOffset(bw, bh)
		for _, h in ipairs(groupHandles) do
			h.frame.Position = UDim2.fromOffset(mnX - vp.X + h.spec.a.X * bw, mnY - vp.Y + h.spec.a.Y * bh)
		end
		-- Group dims tip under the union box (design px).
		local zoom = math.max(0.001, self.store.view.zoom)
		sizeLabel.Text = Util.fmt(Util.round(bw / zoom, 1)) .. " × " .. Util.fmt(Util.round(bh / zoom, 1))
		sizePill.Position = UDim2.fromOffset(mnX - vp.X + bw / 2, mnY - vp.Y + bh + 8)
	end
	self._repos()
end

-- Move the existing outline + handles to track the live instance rects, without
-- destroying and rebuilding them (cheap; called every frame during a drag).
-- Falls back to a full rebuild if no layout closure exists yet.
function Handles:reposition()
	if self._repos then
		self._repos()
	else
		self:update()
	end
end

return Handles
