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

function Renderer:_reconcile(node, parentInstance: Instance, index: number, live: { [string]: boolean })
	local inst = self.idMap[node.id]
	if not inst or inst.ClassName ~= node.className then
		if inst then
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
	if document.props.BackgroundColor3 then
		self.artboard.BackgroundColor3 = document.props.BackgroundColor3
	end
	self.artboard.BackgroundTransparency = document.props.BackgroundTransparency or 0
	self.artboard.ClipsDescendants = document.props.ClipsDescendants ~= false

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
