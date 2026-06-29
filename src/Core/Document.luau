-- Document: the node tree (single source of truth) and pure tree operations.
-- Nothing here knows about rendering or the UI; it is plain data manipulation.

local Util = require(script.Parent.Util)
local NodeTypes = require(script.Parent.NodeTypes)

local Document = {}

export type Node = {
	id: string,
	kind: string,
	className: string,
	name: string,
	locked: boolean,
	props: { [string]: any },
	children: { Node },
	canvasSize: Vector2?, -- only on the root node
}

-- A new, empty document: a Screen root sized to a reference resolution. `guiType`
-- is the container it exports to (ScreenGui / SurfaceGui / BillboardGui).
function Document.new(): Node
	local root = NodeTypes.create("Screen") :: any
	root.name = "Screen"
	root.canvasSize = Vector2.new(1280, 720)
	root.guiType = "ScreenGui"
	return root
end

function Document.createNode(kind: string, overrides: { [string]: any }?): Node
	return NodeTypes.create(kind, overrides) :: any
end

function Document.isModifier(node: Node): boolean
	return NodeTypes.isModifierClass(node.className)
end

-- Whether a node may accept child nodes dropped/inserted under it.
function Document.canHaveChildren(node: Node): boolean
	local def = NodeTypes.get(node.kind)
	if not def then
		return false
	end
	return def.container == true and not def.isModifier
end

-- Depth-first search returning the node plus its parent and child index.
function Document.find(root: Node, id: string): (Node?, Node?, number?)
	if root.id == id then
		return root, nil, nil
	end
	local function recurse(parent: Node): (Node?, Node?, number?)
		for index, child in ipairs(parent.children) do
			if child.id == id then
				return child, parent, index
			end
			local found, fp, fi = recurse(child)
			if found then
				return found, fp, fi
			end
		end
		return nil, nil, nil
	end
	return recurse(root)
end

-- Visit every node. fn(node, parent, depth). Return false from fn to skip the
-- node's subtree.
function Document.walk(root: Node, fn: (Node, Node?, number) -> any)
	local function recurse(node: Node, parent: Node?, depth: number)
		local descend = fn(node, parent, depth)
		if descend == false then
			return
		end
		for _, child in ipairs(node.children) do
			recurse(child, node, depth + 1)
		end
	end
	recurse(root, nil, 0)
end

-- Exact clone (ids preserved) — used for history snapshots.
function Document.clone(node: Node): Node
	return Util.deepCopy(node)
end

-- Clone with brand-new ids throughout — used for duplicate / paste.
function Document.cloneFresh(node: Node): Node
	local copy = Util.deepCopy(node)
	local function reid(n: Node)
		n.id = Util.newId()
		for _, c in ipairs(n.children) do
			reid(c)
		end
	end
	reid(copy)
	return copy
end

-- Ordered chain of nodes from the root down to `id` (inclusive), or nil.
function Document.pathTo(root: Node, id: string): { Node }?
	local result: { Node }? = nil
	local function rec(node: Node, trail: { Node })
		local t = table.clone(trail)
		table.insert(t, node)
		if node.id == id then
			result = t
			return true
		end
		for _, child in ipairs(node.children) do
			if rec(child, t) then
				return true
			end
		end
		return false
	end
	rec(root, {})
	return result
end

function Document.indexOfChild(parent: Node, child: Node): number?
	for i, c in ipairs(parent.children) do
		if c == child or c.id == child.id then
			return i
		end
	end
	return nil
end

function Document.insert(parent: Node, node: Node, index: number?)
	local n = #parent.children + 1
	local i = index and math.clamp(index, 1, n) or n
	table.insert(parent.children, i, node)
end

-- Remove a node by id. Returns the node, its old parent and old index.
function Document.removeById(root: Node, id: string): (Node?, Node?, number?)
	local node, parent, index = Document.find(root, id)
	if node and parent and index then
		table.remove(parent.children, index)
		return node, parent, index
	end
	return nil, nil, nil
end

-- Count of GuiObject (non-modifier) descendants, for labels.
function Document.countElements(root: Node): number
	local count = 0
	Document.walk(root, function(node)
		if node ~= root and not Document.isModifier(node) then
			count += 1
		end
	end)
	return count
end

-- Ordered chain of a node's ancestors, from the root down to (but excluding) the
-- node itself. Empty if the node is the root or not found. Used to auto-expand the
-- Layers tree so a selected node is revealed.
function Document.ancestorsOf(root: Node, id: string): { Node }
	local path = Document.pathTo(root, id)
	if not path then
		return {}
	end
	table.remove(path) -- drop the node itself; keep its ancestors
	return path
end

-- The siblings of `id` (the children array of its parent) plus its index in that
-- array. Returns nil if the node is the root or not found. Used for Tab cycling
-- and contiguous range selection.
function Document.siblingsOf(root: Node, id: string): ({ Node }?, number?)
	local _, parent, index = Document.find(root, id)
	if parent and index then
		return parent.children, index
	end
	return nil, nil
end

-- The nearest common ancestor of a set of ids, or the root as a fallback. Used to
-- scope grouping and align/distribute.
function Document.commonParent(root: Node, ids: { string }): Node?
	local paths = {}
	for _, id in ipairs(ids) do
		local p = Document.pathTo(root, id)
		if p then
			table.insert(paths, p)
		end
	end
	if #paths == 0 then
		return root
	end
	local common = root
	local depth = 1
	while true do
		local candidate: Node? = paths[1][depth]
		if not candidate then
			break
		end
		for _, p in ipairs(paths) do
			if p[depth] ~= candidate then
				return common
			end
		end
		-- Don't descend past a node that is itself one of the ids.
		if table.find(ids, candidate.id) then
			return common
		end
		common = candidate
		depth += 1
	end
	return common
end

-- Set of every id in a subtree (inclusive). Used to exclude a dragged subtree from
-- canvas reparent hit-testing.
function Document.descendantIdSet(node: Node): { [string]: boolean }
	local set = {}
	Document.walk(node, function(n)
		set[n.id] = true
	end)
	return set
end

-- Flatten the tree into the same top-to-bottom order the Layers panel shows:
-- depth-first, honoring per-node expanded state and the show-modifiers flag.
-- opts = { isExpanded: (id)->bool, showModifiers: bool }. Each entry is
-- { node, parent, depth }. Shared by the Layers rebuild and range selection so
-- both agree on row order.
function Document.flatten(root: Node, opts): { { node: Node, parent: Node?, depth: number } }
	opts = opts or {}
	local isExpanded = opts.isExpanded
	local showModifiers = opts.showModifiers == true
	local out = {}
	local function rec(node: Node, parent: Node?, depth: number)
		if Document.isModifier(node) and not showModifiers then
			return
		end
		table.insert(out, { node = node, parent = parent, depth = depth })
		if isExpanded and not isExpanded(node.id) then
			return
		end
		for _, child in ipairs(node.children) do
			rec(child, node, depth + 1)
		end
	end
	rec(root, nil, 0)
	return out
end

-- Design-pixel geometry ---------------------------------------------------
-- "Design px" is the layout in the artboard's own coordinate space (canvasSize
-- at the root), independent of zoom and of the live rendered instances. Computed
-- purely from the tree so both the inspector and Store can use it (e.g. to show
-- Figma-style top-left X/Y and to apply constraints with correct margins).

local function canvasOf(root: Node): Vector2
	return root.canvasSize or Vector2.new(1280, 720)
end

-- The node's size in design px (parent size * Size.Scale + Size.Offset down the chain).
function Document.designSize(root: Node, id: string): Vector2
	local path = Document.pathTo(root, id)
	local size = canvasOf(root)
	if not path then
		return size
	end
	for i = 2, #path do -- skip root (its design size is the canvas)
		local s = path[i].props.Size or UDim2.new()
		size = Vector2.new(size.X * s.X.Scale + s.X.Offset, size.Y * s.Y.Scale + s.Y.Offset)
	end
	return size
end

-- The design-px size of a node's parent (the canvas for top-level nodes).
function Document.parentDesignSize(root: Node, id: string): Vector2
	local _, parent = Document.find(root, id)
	if not parent or parent == root then
		return canvasOf(root)
	end
	return Document.designSize(root, parent.id)
end

-- The node's top-left corner within its parent, in design px (accounts for the
-- AnchorPoint — Position is the anchor's location, the top-left is offset back).
function Document.designTopLeft(root: Node, id: string): Vector2
	local node = Document.find(root, id)
	if not node then
		return Vector2.new(0, 0)
	end
	local pd = Document.parentDesignSize(root, id)
	local ds = Document.designSize(root, id)
	local pos = node.props.Position or UDim2.new()
	local anc = node.props.AnchorPoint or Vector2.new(0, 0)
	return Vector2.new(
		(pd.X * pos.X.Scale + pos.X.Offset) - anc.X * ds.X,
		(pd.Y * pos.Y.Scale + pos.Y.Offset) - anc.Y * ds.Y
	)
end

-- Bake the whole tree to pixel offsets: every node keeps its current on-canvas
-- position/size but expressed as pure Offset (Scale 0, AnchorPoint unchanged). Used
-- to convert an imported scale-based document to the editor's offset-primary system.
-- Rects are measured from the original tree first, then written, so the conversion
-- is self-consistent.
function Document.bakeToOffset(root: Node)
	local rects = {}
	Document.walk(root, function(node)
		if node == root then
			return
		end
		local pd = Document.parentDesignSize(root, node.id)
		local ds = Document.designSize(root, node.id)
		local pos = node.props.Position or UDim2.new()
		rects[node.id] = {
			w = ds.X,
			h = ds.Y,
			ax = pd.X * pos.X.Scale + pos.X.Offset, -- anchored position
			ay = pd.Y * pos.Y.Scale + pos.Y.Offset,
		}
	end)
	for id, r in pairs(rects) do
		local node = Document.find(root, id)
		if node then
			node.props.Size = UDim2.fromOffset(math.floor(r.w + 0.5), math.floor(r.h + 0.5))
			node.props.Position = UDim2.fromOffset(math.floor(r.ax + 0.5), math.floor(r.ay + 0.5))
		end
	end
end

-- True if `maybeAncestor` is the same as, or an ancestor of, the node `id`.
-- Used to forbid reparenting a node into its own subtree.
function Document.isAncestor(root: Node, maybeAncestorId: string, id: string): boolean
	if maybeAncestorId == id then
		return true
	end
	local node = Document.find(root, maybeAncestorId)
	if not node then
		return false
	end
	local found = false
	Document.walk(node, function(n)
		if n.id == id then
			found = true
		end
	end)
	return found
end

return Document
