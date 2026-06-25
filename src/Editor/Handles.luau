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

				-- Snap the moving edges to siblings / parent (Alt bypasses).
				local guides = {}
				if self.canvas and not altHeld() then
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

function Handles:update()
	self.layer:ClearAllChildren()
	local store = self.store
	local sel = store:getSelectedNodes()
	if #sel == 0 then
		return
	end
	local pal = Theme.palette()
	local vpAbs = self.viewport.AbsolutePosition

	for _, node in ipairs(sel) do
		local inst = self.renderer:getInstance(node.id)
		if inst and inst:IsA("GuiObject") then
			local rectPos = inst.AbsolutePosition - vpAbs
			local rectSize = inst.AbsoluteSize
			outline(self.layer, rectPos.X, rectPos.Y, rectSize.X, rectSize.Y, pal.accent, 1.5, 21)
		end
	end

	local primary = store:primary()
	if primary then
		local inst = self.renderer:getInstance(primary.id)
		if inst and inst:IsA("GuiObject") then
			self:_buildResizeHandles(primary, inst, vpAbs, pal)
		end
	end
end

return Handles
