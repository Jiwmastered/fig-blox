-- Store: the single source of truth. Every document mutation goes through here,
-- which keeps undo history and notifies subscribers. Panels read store state and
-- call store methods; they never mutate the tree directly or talk to each other.
--
-- changed signal tags:
--   "document"  the node tree changed (re-render canvas, layers, inspector)
--   "selection" the selection changed
--   "view"      pan/zoom/expanded/ui-only state changed

local Signal = require(script.Parent.Signal)
local History = require(script.Parent.History)
local Document = require(script.Parent.Document)
local NodeTypes = require(script.Parent.NodeTypes)

local Store = {}
Store.__index = Store

function Store.new()
	local self = setmetatable({}, Store)
	self.document = Document.new()
	self.selection = {} :: { string } -- ordered ids
	self.expanded = {} :: { [string]: boolean }
	self.view = { zoom = 1, panX = 0, panY = 0 }
	self.showModifiers = false
	self.history = History.new()
	self.changed = Signal.new()
	self.expanded[self.document.id] = true
	return self
end

function Store:subscribe(fn: (string) -> ())
	return self.changed:Connect(fn)
end

function Store:_emit(tag: string)
	self.changed:Fire(tag)
end

-- Lookups ----------------------------------------------------------------

function Store:getNode(id: string)
	local node = Document.find(self.document, id)
	return node
end

function Store:getParent(id: string)
	local _, parent = Document.find(self.document, id)
	return parent
end

function Store:isSelected(id: string): boolean
	return table.find(self.selection, id) ~= nil
end

function Store:getSelectedNodes()
	local out = {}
	for _, id in ipairs(self.selection) do
		local node = Document.find(self.document, id)
		if node then
			table.insert(out, node)
		end
	end
	return out
end

function Store:primary()
	local id = self.selection[#self.selection]
	if not id then
		return nil
	end
	return Document.find(self.document, id)
end

-- Selection --------------------------------------------------------------

function Store:setSelection(ids: { string })
	self.selection = table.clone(ids)
	self:_emit("selection")
end

function Store:selectOnly(id: string?)
	if id then
		self.selection = { id }
	else
		self.selection = {}
	end
	self:_emit("selection")
end

function Store:addToSelection(id: string)
	if not self:isSelected(id) then
		table.insert(self.selection, id)
		self:_emit("selection")
	end
end

function Store:toggleSelection(id: string)
	local i = table.find(self.selection, id)
	if i then
		table.remove(self.selection, i)
	else
		table.insert(self.selection, id)
	end
	self:_emit("selection")
end

function Store:clearSelection()
	if #self.selection > 0 then
		self.selection = {}
		self:_emit("selection")
	end
end

function Store:_pruneSelection()
	local kept = {}
	for _, id in ipairs(self.selection) do
		if Document.find(self.document, id) then
			table.insert(kept, id)
		end
	end
	self.selection = kept
end

-- Mutation plumbing ------------------------------------------------------

-- Record an undo point. Call once before a logical change (or once at the start
-- of a continuous gesture like a drag).
function Store:record()
	self.history:snapshot(self.document)
end

-- Run `fn(document)` then notify. Does NOT record history.
function Store:mutate(fn: (any) -> (), tag: string?)
	fn(self.document)
	self:_emit(tag or "document")
end

-- Record + mutate, for discrete one-shot actions.
function Store:action(fn: (any) -> (), tag: string?)
	self:record()
	self:mutate(fn, tag)
end

function Store:canUndo(): boolean
	return self.history:canUndo()
end

function Store:canRedo(): boolean
	return self.history:canRedo()
end

function Store:undo()
	local prev = self.history:undo(self.document)
	if prev then
		self.document = prev
		self:_pruneSelection()
		self:_emit("document")
	end
end

function Store:redo()
	local nxt = self.history:redo(self.document)
	if nxt then
		self.document = nxt
		self:_pruneSelection()
		self:_emit("document")
	end
end

-- High-level operations --------------------------------------------------

-- Choose the parent a freshly-inserted node should go under.
function Store:_insertionParent(): any
	local sel = self:primary()
	if not sel then
		return self.document
	end
	if Document.canHaveChildren(sel) then
		return sel
	end
	return self:getParent(sel.id) or self.document
end

function Store:insertNode(kind: string, parentId: string?, index: number?)
	local parent = parentId and self:getNode(parentId) or self:_insertionParent()
	if not parent then
		parent = self.document
	end
	local node = Document.createNode(kind)
	self:record()
	Document.insert(parent, node, index)
	self.expanded[parent.id] = true
	self.selection = { node.id }
	self:_emit("document")
	self:_emit("selection")
	return node
end

function Store:deleteSelection()
	if #self.selection == 0 then
		return
	end
	self:record()
	for _, id in ipairs(table.clone(self.selection)) do
		Document.removeById(self.document, id)
	end
	self.selection = {}
	self:_emit("document")
	self:_emit("selection")
end

function Store:duplicateSelection()
	if #self.selection == 0 then
		return
	end
	self:record()
	local newIds = {}
	for _, id in ipairs(self.selection) do
		local node, parent, index = Document.find(self.document, id)
		if node and parent and index then
			local copy = Document.cloneFresh(node)
			copy.name = node.name .. " copy"
			Document.insert(parent, copy, index + 1)
			table.insert(newIds, copy.id)
		end
	end
	self.selection = newIds
	self:_emit("document")
	self:_emit("selection")
end

-- Group the current selection into a new transparent Frame. v1 only groups
-- siblings that share a parent; the group fills the parent so children keep
-- their on-screen positions.
function Store:groupSelection()
	if #self.selection < 1 then
		return
	end
	local entries = {}
	local parent
	for _, id in ipairs(self.selection) do
		local node, p, idx = Document.find(self.document, id)
		if node and p and idx then
			if not parent then
				parent = p
			end
			if p ~= parent then
				return -- mixed parents: not supported in v1
			end
			table.insert(entries, { node = node, index = idx })
		end
	end
	if #entries == 0 or not parent then
		return
	end
	table.sort(entries, function(a, b)
		return a.index < b.index
	end)
	local insertIndex = entries[1].index

	self:record()
	for i = #entries, 1, -1 do
		table.remove(parent.children, entries[i].index)
	end
	local group = Document.createNode("Frame")
	group.name = "Group"
	group.props.BackgroundTransparency = 1
	group.props.Position = UDim2.fromScale(0, 0)
	group.props.Size = UDim2.fromScale(1, 1)
	group.props.AnchorPoint = Vector2.new(0, 0)
	Document.insert(parent, group, insertIndex)
	for _, entry in ipairs(entries) do
		table.insert(group.children, entry.node)
	end
	self.expanded[group.id] = true
	self.selection = { group.id }
	self:_emit("document")
	self:_emit("selection")
end

-- Nudge every selected node by a pixel offset (arrow-key moves).
function Store:nudgeSelection(dx: number, dy: number)
	if #self.selection == 0 then
		return
	end
	self:record()
	for _, id in ipairs(self.selection) do
		local node = Document.find(self.document, id)
		if node then
			local p = node.props.Position or UDim2.new()
			node.props.Position = UDim2.new(p.X.Scale, p.X.Offset + dx, p.Y.Scale, p.Y.Offset + dy)
		end
	end
	self:_emit("document")
end

-- Select every top-level element (direct children of the root).
function Store:selectAll()
	local ids = {}
	for _, child in ipairs(self.document.children) do
		if not Document.isModifier(child) then
			table.insert(ids, child.id)
		end
	end
	self:setSelection(ids)
end

function Store:rename(id: string, name: string)
	local node = self:getNode(id)
	if not node or node.name == name then
		return
	end
	self:action(function()
		node.name = name
	end)
end

function Store:setLocked(id: string, locked: boolean)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:action(function()
		node.locked = locked
	end)
end

function Store:toggleVisible(id: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:action(function()
		node.props.Visible = not (node.props.Visible ~= false)
	end)
end

-- Move a node up/down among its siblings (delta -1 raises, +1 lowers).
function Store:reorder(id: string, delta: number)
	local node, parent, index = Document.find(self.document, id)
	if not (node and parent and index) then
		return
	end
	local target = math.clamp(index + delta, 1, #parent.children)
	if target == index then
		return
	end
	self:action(function()
		table.remove(parent.children, index)
		table.insert(parent.children, target, node)
	end)
end

function Store:bringToFront(id: string)
	local node, parent = Document.find(self.document, id)
	if not (node and parent) then
		return
	end
	self:action(function()
		local i = Document.indexOfChild(parent, node)
		if i then
			table.remove(parent.children, i)
			table.insert(parent.children, node)
		end
	end)
end

function Store:sendToBack(id: string)
	local node, parent = Document.find(self.document, id)
	if not (node and parent) then
		return
	end
	self:action(function()
		local i = Document.indexOfChild(parent, node)
		if i then
			table.remove(parent.children, i)
			table.insert(parent.children, 1, node)
		end
	end)
end

-- Reparent a node. Refuses to drop a node inside its own subtree.
function Store:moveNode(id: string, newParentId: string, index: number?)
	if Document.isAncestor(self.document, id, newParentId) then
		return false
	end
	local newParent = self:getNode(newParentId)
	if not newParent or not Document.canHaveChildren(newParent) then
		return false
	end
	self:record()
	local node = Document.removeById(self.document, id)
	if not node then
		return false
	end
	Document.insert(newParent, node, index)
	self.expanded[newParentId] = true
	self:_emit("document")
	return true
end

-- Property edits ---------------------------------------------------------

-- Low-level property write (no history). Caller records before a gesture.
function Store:setProp(id: string, name: string, value: any)
	local node = self:getNode(id)
	if not node then
		return
	end
	node.props[name] = value
	self:_emit("document")
end

-- Discrete property write (records its own undo point).
function Store:setPropCommit(id: string, name: string, value: any)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	node.props[name] = value
	self:_emit("document")
end

-- Modifiers --------------------------------------------------------------

function Store:getModifier(nodeId: string, className: string)
	local node = self:getNode(nodeId)
	if not node then
		return nil
	end
	for _, child in ipairs(node.children) do
		if child.className == className then
			return child
		end
	end
	return nil
end

-- Get or create a modifier child (records history when creating).
function Store:ensureModifier(nodeId: string, className: string)
	local existing = self:getModifier(nodeId, className)
	if existing then
		return existing
	end
	local node = self:getNode(nodeId)
	if not node then
		return nil
	end
	self:record()
	local mod = Document.createNode(className)
	table.insert(node.children, mod)
	self:_emit("document")
	return mod
end

function Store:removeModifier(nodeId: string, className: string)
	local node = self:getNode(nodeId)
	if not node then
		return
	end
	for i, child in ipairs(node.children) do
		if child.className == className then
			self:record()
			table.remove(node.children, i)
			self:_emit("document")
			return
		end
	end
end

-- View / UI state --------------------------------------------------------

function Store:setView(partial: { [string]: number })
	for k, v in pairs(partial) do
		self.view[k] = v
	end
	self:_emit("view")
end

function Store:setShowModifiers(show: boolean)
	self.showModifiers = show
	self:_emit("view")
end

function Store:isExpanded(id: string): boolean
	return self.expanded[id] == true
end

function Store:setExpanded(id: string, expanded: boolean)
	self.expanded[id] = expanded or nil
	self:_emit("view")
end

function Store:toggleExpanded(id: string)
	self:setExpanded(id, not self:isExpanded(id))
end

-- Document replacement (new / import) ------------------------------------

function Store:setDocument(doc, keepHistory: boolean?)
	self.document = doc
	if not keepHistory then
		self.history:clear()
	end
	self.selection = {}
	self.expanded = { [doc.id] = true }
	self.view = { zoom = 1, panX = 0, panY = 0 }
	self:_emit("document")
	self:_emit("selection")
	self:_emit("view")
end

function Store:getCanvasSize(): Vector2
	return self.document.canvasSize or Vector2.new(1280, 720)
end

function Store:setCanvasSize(size: Vector2)
	self:record()
	self.document.canvasSize = size
	self:_emit("document")
	self:_emit("view") -- the canvas reads canvasSize when applying the view
end

return Store
