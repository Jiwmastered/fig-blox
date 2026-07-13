-- Serializer: round-trips the document between three forms:
--   * real Roblox Instances  (toInstances / fromInstance)  -> export & "browse GUI"
--   * a JSON-safe table       (encode / decode)            -> autosave & clipboard
--
-- Stacking order follows the layer tree: each GuiObject's ZIndex is assigned from
-- its sibling index so later layers paint on top, matching what you see on canvas.

local Util = require(script.Parent.Util)
local NodeTypes = require(script.Parent.NodeTypes)
local Document = require(script.Parent.Document)

local Serializer = {}

-- Instances --------------------------------------------------------------

local function applyProps(instance: Instance, props: { [string]: any })
	for key, value in pairs(props) do
		pcall(function()
			(instance :: any)[key] = value
		end)
	end
end

local function buildInstance(node, parent: Instance)
	local inst = Instance.new(node.className)
	inst.Name = node.name
	applyProps(inst, node.props)
	for index, child in ipairs(node.children) do
		local childInst = buildInstance(child, inst)
		if childInst:IsA("GuiObject") then
			childInst.ZIndex = index
			childInst.LayoutOrder = index -- keep auto-layout order in the exported UI
		end
	end
	inst.Parent = parent
	return inst
end

-- Build the document's container (ScreenGui / SurfaceGui / BillboardGui) from the
-- root, ready to parent into StarterGui (or onto a part). Root props are applied
-- through pcall, so only the ones valid for that container class stick.
function Serializer.toInstances(root): Instance
	local guiType = root.guiType or "ScreenGui"
	local screen = Instance.new(guiType)
	screen.Name = root.name ~= "" and root.name or "FigBloxUI"
	pcall(function()
		(screen :: any).ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	end)
	applyProps(screen, root.props)
	if guiType == "SurfaceGui" and root.canvasSize then
		pcall(function()
			(screen :: any).CanvasSize = root.canvasSize
		end)
	end
	for index, child in ipairs(root.children) do
		local inst = buildInstance(child, screen)
		if inst:IsA("GuiObject") then
			inst.ZIndex = index
			inst.LayoutOrder = index
		end
	end
	return screen
end

local function readProps(instance: Instance, kind: string): { [string]: any }
	local def = NodeTypes.get(kind)
	local props = {}
	if def then
		for key in pairs(def.defaults()) do
			local ok, val = pcall(function()
				return (instance :: any)[key]
			end)
			if ok and val ~= nil then
				props[key] = val
			end
		end
	end
	return props
end

local function buildNode(instance: Instance)
	local kind = NodeTypes.kindForClass(instance.ClassName)
	if not kind then
		return nil
	end
	local node = {
		id = Util.newId(),
		kind = kind,
		className = instance.ClassName,
		name = instance.Name,
		locked = false,
		props = readProps(instance, kind),
		children = {},
	}
	for _, child in ipairs(instance:GetChildren()) do
		local childNode = buildNode(child)
		if childNode then
			table.insert(node.children, childNode)
		end
	end
	return node
end

-- Import an existing GUI instance into a fresh document (Screen root).
function Serializer.fromInstance(instance: Instance)
	local root = Document.new()
	root.children = {}
	root.name = instance.Name

	if instance:IsA("LayerCollector") then
		-- ScreenGui / BillboardGui / SurfaceGui: import its children + remember the type.
		root.guiType = instance.ClassName
		if instance:IsA("SurfaceGui") then
			local ok, cs = pcall(function()
				return (instance :: any).CanvasSize
			end)
			if ok and typeof(cs) == "Vector2" and cs.X > 0 and cs.Y > 0 then
				root.canvasSize = cs
			end
		end
		for _, child in ipairs(instance:GetChildren()) do
			local node = buildNode(child)
			if node then
				table.insert(root.children, node)
			end
		end
	elseif instance:IsA("GuiObject") then
		local node = buildNode(instance)
		if node then
			table.insert(root.children, node)
		end
	else
		return nil
	end
	return root
end

-- JSON-safe encode / decode ---------------------------------------------

local function encodeValue(v: any): any
	local t = typeof(v)
	if t == "number" or t == "string" or t == "boolean" then
		return v
	elseif t == "UDim2" then
		return { _t = "UDim2", v = { v.X.Scale, v.X.Offset, v.Y.Scale, v.Y.Offset } }
	elseif t == "UDim" then
		return { _t = "UDim", v = { v.Scale, v.Offset } }
	elseif t == "Vector2" then
		return { _t = "Vector2", v = { v.X, v.Y } }
	elseif t == "Rect" then
		return { _t = "Rect", v = { v.Min.X, v.Min.Y, v.Max.X, v.Max.Y } }
	elseif t == "Color3" then
		return { _t = "Color3", v = { v.R, v.G, v.B } }
	elseif t == "EnumItem" then
		local etype = tostring(v.EnumType):gsub("^Enum%.", "")
		return { _t = "Enum", e = etype, n = v.Name }
	elseif t == "Font" then
		return { _t = "Font", family = v.Family, weight = v.Weight.Name, style = v.Style.Name }
	elseif t == "ColorSequence" then
		local k = {}
		for _, kp in ipairs(v.Keypoints) do
			table.insert(k, { kp.Time, kp.Value.R, kp.Value.G, kp.Value.B })
		end
		return { _t = "ColorSequence", k = k }
	elseif t == "NumberSequence" then
		local k = {}
		for _, kp in ipairs(v.Keypoints) do
			table.insert(k, { kp.Time, kp.Value })
		end
		return { _t = "NumberSequence", k = k }
	end
	return nil
end

local function decodeValue(v: any): any
	if type(v) ~= "table" then
		return v
	end
	local t = v._t
	if t == "UDim2" then
		return UDim2.new(v.v[1], v.v[2], v.v[3], v.v[4])
	elseif t == "UDim" then
		return UDim.new(v.v[1], v.v[2])
	elseif t == "Vector2" then
		return Vector2.new(v.v[1], v.v[2])
	elseif t == "Rect" then
		return Rect.new(v.v[1], v.v[2], v.v[3], v.v[4])
	elseif t == "Color3" then
		return Color3.new(v.v[1], v.v[2], v.v[3])
	elseif t == "Enum" then
		local ok, item = pcall(function()
			return (Enum :: any)[v.e][v.n]
		end)
		return ok and item or nil
	elseif t == "Font" then
		local ok, font = pcall(function()
			return Font.new(v.family, (Enum.FontWeight :: any)[v.weight], (Enum.FontStyle :: any)[v.style])
		end)
		return ok and font or nil
	elseif t == "ColorSequence" then
		local kps = {}
		for _, e in ipairs(v.k) do
			table.insert(kps, ColorSequenceKeypoint.new(e[1], Color3.new(e[2], e[3], e[4])))
		end
		return ColorSequence.new(kps)
	elseif t == "NumberSequence" then
		local kps = {}
		for _, e in ipairs(v.k) do
			table.insert(kps, NumberSequenceKeypoint.new(e[1], e[2]))
		end
		return NumberSequence.new(kps)
	end
	return nil
end

local function encodeNode(node): any
	local props = {}
	for k, v in pairs(node.props) do
		local enc = encodeValue(v)
		if enc ~= nil then
			props[k] = enc
		end
	end
	local children = {}
	for _, child in ipairs(node.children) do
		table.insert(children, encodeNode(child))
	end
	local out = {
		id = node.id,
		kind = node.kind,
		className = node.className,
		name = node.name,
		locked = node.locked or false,
		isGroup = node.isGroup or nil,
		constraints = node.constraints or nil, -- plain string table; JSON-safe as-is
		props = props,
		children = children,
	}
	if node.canvasSize then
		out.canvasSize = { node.canvasSize.X, node.canvasSize.Y }
	end
	if node.guiType then
		out.guiType = node.guiType
	end
	return out
end

local function decodeNode(data): any
	local props = {}
	for k, v in pairs(data.props or {}) do
		local dec = decodeValue(v)
		if dec ~= nil then
			props[k] = dec
		end
	end
	local children = {}
	for _, child in ipairs(data.children or {}) do
		table.insert(children, decodeNode(child))
	end
	local node = {
		id = data.id or Util.newId(),
		kind = data.kind,
		className = data.className,
		name = data.name or data.kind,
		locked = data.locked or false,
		isGroup = data.isGroup or nil,
		constraints = (type(data.constraints) == "table") and data.constraints or nil,
		props = props,
		children = children,
	}
	if data.canvasSize then
		node.canvasSize = Vector2.new(data.canvasSize[1], data.canvasSize[2])
	end
	if data.guiType then
		node.guiType = data.guiType
	end
	return node
end

function Serializer.encode(root): any
	return encodeNode(root)
end

function Serializer.decode(data): any
	return decodeNode(data)
end

return Serializer
