-- Renderer: materialises the document node tree into live Instances inside the
-- canvas artboard. It reconciles (reuses instances by node id) instead of
-- rebuilding, so references stay valid across edits and dragging stays smooth.
--
-- Rendered objects are made non-interactive (Active=false, buttons don't show
-- pressed states) so the canvas input-catcher can do its own hit-testing.

local Renderer = {}
Renderer.__index = Renderer

function Renderer.new(artboard: Frame)
	return setmetatable({
		artboard = artboard,
		idMap = {} :: { [string]: Instance },
	}, Renderer)
end

function Renderer:getInstance(id: string): Instance?
	return self.idMap[id]
end

-- Cheap live update of a single node's transform (no full re-render, no pcall).
-- Used during canvas drags so moving/resizing one element doesn't reconcile the
-- whole tree every frame.
function Renderer:applyTransform(node)
	local inst = self.idMap[node.id]
	if inst and inst:IsA("GuiObject") then
		local p = node.props
		if p.Position ~= nil then
			inst.Position = p.Position
		end
		if p.Size ~= nil then
			inst.Size = p.Size
		end
		if p.Rotation ~= nil then
			inst.Rotation = p.Rotation
		end
		if p.AnchorPoint ~= nil then
			inst.AnchorPoint = p.AnchorPoint
		end
	end
end

local function applyProps(inst: Instance, props: { [string]: any })
	for key, value in pairs(props) do
		pcall(function()
			(inst :: any)[key] = value
		end)
	end
end

local function makeInert(inst: Instance)
	if inst:IsA("GuiButton") then
		pcall(function()
			(inst :: any).AutoButtonColor = false
		end)
	end
	if inst:IsA("TextBox") then
		(inst :: TextBox).TextEditable = false
	end
	if inst:IsA("GuiObject") then
		inst.Active = false
		inst.Selectable = false
	end
end

-- Drop a node's whole subtree from idMap. Used when a className change forces the
-- instance to be recreated: destroying it also destroys (and LOCKS the Parent of)
-- every descendant instance, so the stale idMap entries must be cleared or the next
-- reconcile pass would try to reuse a destroyed child and hit "Parent is locked".
function Renderer:_forgetSubtree(node)
	for _, child in ipairs(node.children) do
		self:_forgetSubtree(child)
	end
	self.idMap[node.id] = nil
end

function Renderer:_reconcile(node, parentInstance: Instance, index: number, live: { [string]: boolean })
	local inst = self.idMap[node.id]
	if not inst or inst.ClassName ~= node.className then
		if inst then
			-- Forget the children first: Destroy() will take them with it.
			for _, child in ipairs(node.children) do
				self:_forgetSubtree(child)
			end
			inst:Destroy()
		end
		inst = Instance.new(node.className)
		self.idMap[node.id] = inst
	end

	inst.Name = node.name
	applyProps(inst, node.props)
	makeInert(inst)
	if inst:IsA("GuiObject") then
		inst.ZIndex = index
		-- Drive UIListLayout/UIGridLayout order from the layer order too. Reconcile
		-- reuses instances in place, so Instance child-order goes stale after a
		-- reorder; a SortOrder.LayoutOrder layout would ignore the change without this.
		inst.LayoutOrder = index
	end
	inst.Parent = parentInstance
	live[node.id] = true

	for i, child in ipairs(node.children) do
		self:_reconcile(child, inst, i, live)
	end
end

-- Render the whole document. The root node maps to the (externally sized)
-- artboard frame; only its fill is applied here.
function Renderer:render(document)
	local live: { [string]: boolean } = {}
	self.idMap[document.id] = self.artboard
	live[document.id] = true

	self.artboard.Name = document.name
	-- The artboard's geometry is owned by the canvas view (world size = canvasSize);
	-- enforce it so stray writes to the root can never wedge the artboard.
	self.artboard.Position = UDim2.fromOffset(0, 0)
	self.artboard.Size = UDim2.fromScale(1, 1)
	self.artboard.AnchorPoint = Vector2.new(0, 0)
	if document.props.BackgroundColor3 then
		self.artboard.BackgroundColor3 = document.props.BackgroundColor3
	end
	self.artboard.BackgroundTransparency = document.props.BackgroundTransparency or 0
	-- Don't clip by default: a ScreenGui doesn't clip, and you should be able to place
	-- objects outside the screen rect and still see them (only the viewport clips).
	self.artboard.ClipsDescendants = document.props.ClipsDescendants == true

	for i, child in ipairs(document.children) do
		self:_reconcile(child, self.artboard, i, live)
	end

	-- Sweep instances whose nodes were removed.
	for id, inst in pairs(self.idMap) do
		if not live[id] and inst ~= self.artboard then
			inst:Destroy()
			self.idMap[id] = nil
		end
	end
end

return Renderer
