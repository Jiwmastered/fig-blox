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

local UserInputService = game:GetService("UserInputService")

local function altHeld()
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt) or UserInputService:IsKeyDown(Enum.KeyCode.RightAlt)
end
local function shiftHeld()
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
end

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

-- Convert a desired widget-space absolute rect into the node's Position/Size,
-- keeping existing offsets and anchor.
function Handles:_applyRect(node, parentInst: Instance, absX, absY, absW, absH)
	local zoom = self.store.view.zoom
	local pPos = parentInst.AbsolutePosition
	local pSize = parentInst.AbsoluteSize
	local px = math.max(1, pSize.X)
	local py = math.max(1, pSize.Y)

	local curPos = node.props.Position or UDim2.new()
	local curSize = node.props.Size or UDim2.new()
	local anchor = node.props.AnchorPoint or Vector2.new(0, 0)

	local sizeOffX = curSize.X.Offset * zoom
	local sizeOffY = curSize.Y.Offset * zoom
	local posOffX = curPos.X.Offset * zoom
	local posOffY = curPos.Y.Offset * zoom

	local sizeScaleX = (absW - sizeOffX) / px
	local sizeScaleY = (absH - sizeOffY) / py
	local posScaleX = (absX - pPos.X - posOffX + anchor.X * absW) / px
	local posScaleY = (absY - pPos.Y - posOffY + anchor.Y * absH) / py

	self.store:setProp(node.id, "Size",
		UDim2.new(Util.round(sizeScaleX, 4), curSize.X.Offset, Util.round(sizeScaleY, 4), curSize.Y.Offset))
	self.store:setProp(node.id, "Position",
		UDim2.new(Util.round(posScaleX, 4), curPos.X.Offset, Util.round(posScaleY, 4), curPos.Y.Offset))
end

function Handles:_buildResizeHandles(node, inst: Instance, vpAbs: Vector2, pal)
	local _, parent = Document.find(self.store.document, node.id)
	local parentInst = parent and self.renderer:getInstance(parent.id) or self.renderer.artboard
	local hs = Theme.metrics.handleSize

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

		local function reposition()
			local rectPos = inst.AbsolutePosition - vpAbs
			local rectSize = inst.AbsoluteSize
			handle.Position = UDim2.fromOffset(
				rectPos.X + spec.a.X * rectSize.X,
				rectPos.Y + spec.a.Y * rectSize.Y
			)
		end
		reposition()

		handle.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
				return
			end
			local startMouse = Vector2.new(input.Position.X, input.Position.Y)
			local startX = inst.AbsolutePosition.X
			local startY = inst.AbsolutePosition.Y
			local startW = inst.AbsoluteSize.X
			local startH = inst.AbsoluteSize.Y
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

				-- Snap the moving edges to siblings / parent (off while modifying ratio
				-- or resizing from center, so the snap doesn't fight the modifier).
				local guides = {}
				if self.canvas and not altHeld() and not shiftHeld() then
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
				self:_applyRect(node, parentInst, nx, ny, nw, nh)
				if self.canvas then
					self.canvas:drawGuides(guides)
				end
				self:update()
			end, function()
				if self.canvas then
					self.canvas:drawGuides({})
				end
			end)
		end)
	end
end

-- Scale every selected node's rect by the same factor the group box is being
-- resized by (Figma multi-select transform). `items` carries each node's start
-- rect + parent instance; `b` is the group box at drag start.
function Handles:_buildGroupResizeHandles(sel, box, vpAbs, pal)
	for _, spec in ipairs(SPECS) do
		local handle = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundColor3 = Color3.new(1, 1, 1),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(Theme.metrics.handleSize, Theme.metrics.handleSize),
			Position = UDim2.fromOffset(box.x - vpAbs.X + spec.a.X * box.w, box.y - vpAbs.Y + spec.a.Y * box.h),
			ZIndex = 22,
			Parent = self.layer,
			Children = { Widgets.corner(2), Widgets.stroke(pal.accent, 1.5) },
		})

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
					self:_applyRect(it.node, it.parentInst, nx + (it.x - b.x) * sx, ny + (it.y - b.y) * sy, it.w * sx, it.h * sy)
				end
				self:update()
			end)
		end)
	end
end

-- A round handle above the selection that rotates the node about its center.
-- Shift snaps to 15°. (Resize of rotated nodes stays AABB-based for now.)
function Handles:_buildRotateHandle(node, inst: Instance, vpAbs: Vector2, pal)
	local gi = inst :: GuiObject
	local cx = gi.AbsolutePosition.X - vpAbs.X + gi.AbsoluteSize.X / 2
	local topY = gi.AbsolutePosition.Y - vpAbs.Y - 18
	local handle = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.accent,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromOffset(cx, topY),
		Size = UDim2.fromOffset(Theme.metrics.handleSize, Theme.metrics.handleSize),
		ZIndex = 22,
		Parent = self.layer,
		Children = { Widgets.corner(99), Widgets.stroke(Color3.new(1, 1, 1), 1.5) },
	})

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
			self.store:setProp(node.id, "Rotation", deg)
			self:update()
		end)
	end)
end

function Handles:update()
	self.layer:ClearAllChildren()
	local store = self.store
	local sel = store:getSelectedNodes()
	if #sel == 0 then
		return
	end
	local pal = Theme.palette()
	local vpAbs = self.viewport.AbsolutePosition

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
			outline(self.layer, entry.r.x - vpAbs.X, entry.r.y - vpAbs.Y, entry.r.w, entry.r.h, pal.accent, 1.5, 21)
			self:_buildResizeHandles(entry.node, entry.inst, vpAbs, pal)
			self:_buildRotateHandle(entry.node, entry.inst, vpAbs, pal)
		end
		return
	end

	-- Multi-select: thin per-node outlines + one group box with handles.
	for _, entry in pairs(rects) do
		outline(self.layer, entry.r.x - vpAbs.X, entry.r.y - vpAbs.Y, entry.r.w, entry.r.h, pal.accent, 1, 21)
	end
	local box = { x = minX, y = minY, w = maxX - minX, h = maxY - minY }
	outline(self.layer, box.x - vpAbs.X, box.y - vpAbs.Y, box.w, box.h, pal.accent, 1.5, 21)
	self:_buildGroupResizeHandles(sel, box, vpAbs, pal)
end

return Handles
