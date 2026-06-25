-- Store: the single source of truth. Every document mutation goes through here,
-- which keeps undo history and notifies subscribers. Panels read store state and
-- call store methods; they never mutate the tree directly or talk to each other.
--
-- changed signal tags:
--   "document"  the node tree changed (re-render canvas, layers, inspector)
--   "selection" the selection changed
--   "view"      pan/zoom/expanded/ui-only/tool state changed
--   "hover"     the hovered node changed (lightweight; canvas + layers tint)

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
	self.selectionAnchor = nil :: string? -- pivot for Shift range-select
	self.context = self.document.id -- the "entered" scope for click resolution
	self.hovered = nil :: string? -- node under the pointer (canvas or layers)
	self.tool = "move" -- active tool: move|frame|rect|ellipse|text|image|hand|scale
	self.expanded = {} :: { [string]: boolean }
	self.view = { zoom = 1, panX = 0, panY = 0 }
	self.showModifiers = false
	self.history = History.new()
	self.changed = Signal.new()
	self._clipboard = nil :: { any }? -- copied node subtrees (in-session)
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
		self.selectionAnchor = id
	else
		self.selection = {}
	end
	self:_emit("selection")
end

-- Select the contiguous run between the current anchor and `targetId`, using the
-- same top-to-bottom order the Layers panel shows. Falls back to a single select.
function Store:selectRange(targetId: string)
	local anchor = self.selectionAnchor or self.selection[1]
	if not anchor or anchor == targetId then
		return self:selectOnly(targetId)
	end
	local entries = Document.flatten(self.document, {
		isExpanded = function(id)
			return self:isExpanded(id)
		end,
		showModifiers = self.showModifiers,
	})
	local ai, ti
	for i, e in ipairs(entries) do
		if e.node.id == anchor then
			ai = i
		end
		if e.node.id == targetId then
			ti = i
		end
	end
	if not ai or not ti then
		return self:selectOnly(targetId)
	end
	if ai > ti then
		ai, ti = ti, ai
	end
	local ids = {}
	for i = ai, ti do
		local node = entries[i].node
		if node.id ~= self.document.id then
			table.insert(ids, node.id)
		end
	end
	self.selection = ids
	-- Keep the existing anchor so the range can be re-dragged from the same pivot.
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
		self.selectionAnchor = id
	end
	self:_emit("selection")
end

function Store:clearSelection()
	self.context = self.document.id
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
	if not Document.find(self.document, self.context) then
		self.context = self.document.id
	end
end

-- Selection context (the "entered" scope) --------------------------------
--
-- `self.context` is the node whose direct children a plain canvas click selects —
-- Figma's "double-click to enter a group" model. resolveClick reads and advances
-- it; the Canvas calls this, then selects the returned id.

-- Point the context at a node's parent, so canvas clicks continue at that depth.
-- Called when selection is driven from the Layers panel / keyboard.
function Store:syncContextTo(id: string?)
	if not id then
		self.context = self.document.id
		return
	end
	local _, parent = Document.find(self.document, id)
	self.context = (parent and parent.id) or self.document.id
end

-- Given the deepest node under the cursor, return the id a click should select and
-- update the context. `opts.double` drills one level deeper than the current
-- selection; a plain click resolves to the direct child of the current context.
function Store:resolveClick(deepestId: string, opts): string
	opts = opts or {}
	local root = self.document
	local path = Document.pathTo(root, deepestId)
	if not path or #path == 0 then
		return deepestId
	end
	local function indexOf(id: string?): number?
		if not id then
			return nil
		end
		for i, n in ipairs(path) do
			if n.id == id then
				return i
			end
		end
		return nil
	end

	if opts.double then
		-- Drill one level below the current primary (or context) toward the hit.
		local primary = self:primary()
		local baseIdx = indexOf(primary and primary.id) or indexOf(self.context) or 1
		local targetIdx = math.min(baseIdx + 1, #path)
		self.context = (path[targetIdx - 1] and path[targetIdx - 1].id) or root.id
		return path[targetIdx].id
	end

	-- Plain click: select the direct child of the current context on the path. If
	-- the hit lies outside the current context, exit back to the root scope.
	local ctxIdx = indexOf(self.context)
	if not ctxIdx then
		self.context = root.id
		ctxIdx = 1
	end
	local targetIdx = math.min(ctxIdx + 1, #path)
	return path[targetIdx].id
end

-- Read-only version of a plain-click resolution, for hover previews (does not
-- touch the context).
function Store:peekClick(deepestId: string): string
	local path = Document.pathTo(self.document, deepestId)
	if not path or #path == 0 then
		return deepestId
	end
	local ctxIdx
	for i, n in ipairs(path) do
		if n.id == self.context then
			ctxIdx = i
		end
	end
	if not ctxIdx then
		ctxIdx = 1
	end
	return path[math.min(ctxIdx + 1, #path)].id
end

-- Keyboard navigation (Figma: Enter drills in, Esc/Shift+Enter steps out, Tab
-- cycles siblings). All keep the context in sync so mouse + keyboard agree.

function Store:selectParent()
	local primary = self:primary()
	if not primary then
		return
	end
	local _, parent = Document.find(self.document, primary.id)
	if not parent or parent.id == self.document.id then
		self:clearSelection() -- already top-level: exit to root scope
		return
	end
	self:syncContextTo(parent.id)
	self:selectOnly(parent.id)
end

function Store:drillSelection()
	local primary = self:primary()
	if not primary then
		return
	end
	for _, child in ipairs(primary.children) do
		if not Document.isModifier(child) then
			self.context = primary.id
			self:selectOnly(child.id)
			self.context = primary.id -- selectOnly leaves context untouched
			return
		end
	end
end

function Store:selectSibling(delta: number)
	local primary = self:primary()
	if not primary then
		return
	end
	local siblings, index = Document.siblingsOf(self.document, primary.id)
	if not siblings then
		return
	end
	local order = {}
	for i, sib in ipairs(siblings) do
		if not Document.isModifier(sib) then
			table.insert(order, i)
		end
	end
	if #order == 0 then
		return
	end
	local pos
	for i, idx in ipairs(order) do
		if idx == index then
			pos = i
		end
	end
	if not pos then
		return
	end
	local nextPos = ((pos - 1 + delta) % #order) + 1
	self:selectOnly(siblings[order[nextPos]].id)
end

-- Hover -------------------------------------------------------------------

function Store:setHover(id: string?)
	if self.hovered == id then
		return
	end
	self.hovered = id
	self:_emit("hover")
end

-- Tools -------------------------------------------------------------------

function Store:setTool(tool: string)
	if self.tool == tool then
		return
	end
	self.tool = tool
	self:_emit("view")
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

-- Clipboard (in-session; survives across documents in the same Studio session).

function Store:copySelection()
	local items = {}
	for _, id in ipairs(self.selection) do
		local node = Document.find(self.document, id)
		if node and node ~= self.document then
			table.insert(items, Document.clone(node))
		end
	end
	if #items > 0 then
		self._clipboard = items
	end
end

function Store:cutSelection()
	self:copySelection()
	self:deleteSelection()
end

function Store:hasClipboard(): boolean
	return self._clipboard ~= nil and #self._clipboard > 0
end

-- Paste the clipboard under the current insertion parent. `inPlace` keeps the
-- original coordinates; otherwise the copies are nudged so they're visible.
function Store:paste(inPlace: boolean?)
	if not self:hasClipboard() then
		return
	end
	local parent = self:_insertionParent()
	self:record()
	local newIds = {}
	for _, snap in ipairs(self._clipboard) do
		local copy = Document.cloneFresh(snap)
		if not inPlace then
			local p = copy.props.Position
			if typeof(p) == "UDim2" then
				copy.props.Position = UDim2.new(p.X.Scale, p.X.Offset + 12, p.Y.Scale, p.Y.Offset + 12)
			end
		end
		Document.insert(parent, copy)
		table.insert(newIds, copy.id)
	end
	self.expanded[parent.id] = true
	self.selection = newIds
	self.selectionAnchor = newIds[#newIds]
	self:_emit("document")
	self:_emit("selection")
end

-- Clone the selection as in-place siblings (no name suffix, no offset) and select
-- the copies. Records one undo point. Used by Alt-drag duplicate on the canvas.
function Store:duplicateInPlace()
	if #self.selection == 0 then
		return
	end
	self:record()
	local newIds = {}
	for _, id in ipairs(self.selection) do
		local node, parent, index = Document.find(self.document, id)
		if node and parent and index then
			local copy = Document.cloneFresh(node)
			Document.insert(parent, copy, index + 1)
			table.insert(newIds, copy.id)
		end
	end
	self.selection = newIds
	self.selectionAnchor = newIds[#newIds]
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

-- Ungroup: splice each selected container's children into its parent at the
-- group's index and drop the group. Child Position/Size are recomposed through the
-- group's transform so they keep their on-screen placement (exact for AnchorPoint
-- (0,0), which is the FigBlox default and always true for groupSelection groups).
function Store:ungroupSelection()
	local groups = {}
	for _, node in ipairs(self:getSelectedNodes()) do
		if node ~= self.document and Document.canHaveChildren(node) then
			for _, c in ipairs(node.children) do
				if not Document.isModifier(c) then
					table.insert(groups, node)
					break
				end
			end
		end
	end
	if #groups == 0 then
		return
	end
	self:record()
	local newSel = {}
	for _, group in ipairs(groups) do
		local _, parent, index = Document.find(self.document, group.id)
		if parent and index then
			local pg = group.props.Position or UDim2.new()
			local sg = group.props.Size or UDim2.fromScale(1, 1)
			table.remove(parent.children, index)
			local insertAt = index
			for _, child in ipairs(group.children) do
				if not Document.isModifier(child) then
					local pc = child.props.Position or UDim2.new()
					local wc = child.props.Size or UDim2.new()
					child.props.Position = UDim2.new(
						pg.X.Scale + pc.X.Scale * sg.X.Scale,
						pg.X.Offset + pc.X.Scale * sg.X.Offset + pc.X.Offset,
						pg.Y.Scale + pc.Y.Scale * sg.Y.Scale,
						pg.Y.Offset + pc.Y.Scale * sg.Y.Offset + pc.Y.Offset
					)
					child.props.Size = UDim2.new(
						wc.X.Scale * sg.X.Scale,
						wc.X.Scale * sg.X.Offset + wc.X.Offset,
						wc.Y.Scale * sg.Y.Scale,
						wc.Y.Scale * sg.Y.Offset + wc.Y.Offset
					)
					table.insert(parent.children, insertAt, child)
					insertAt += 1
					table.insert(newSel, child.id)
				end
			end
		end
	end
	self.selection = newSel
	self:_emit("document")
	self:_emit("selection")
end

-- Align / distribute over the selection's shared bounding box, in the parent's
-- scale space (FigBlox content is scale-based, so edges are exact). Requires the
-- selected nodes to share a parent; otherwise it's a no-op.
function Store:_selectionShareParent()
	local parent, nodes = nil, {}
	for _, id in ipairs(self.selection) do
		local node, p = Document.find(self.document, id)
		if node and p then
			if not parent then
				parent = p
			elseif p ~= parent then
				return nil, {}
			end
			table.insert(nodes, node)
		end
	end
	return parent, nodes
end

local function scaleEdges(node)
	local pos = node.props.Position or UDim2.new()
	local sz = node.props.Size or UDim2.new()
	local anc = node.props.AnchorPoint or Vector2.new(0, 0)
	local w, h = sz.X.Scale, sz.Y.Scale
	local left = pos.X.Scale - anc.X * w
	local top = pos.Y.Scale - anc.Y * h
	return { pos = pos, anc = anc, w = w, h = h, left = left, top = top, right = left + w, bottom = top + h }
end

function Store:alignSelection(mode: string)
	local parent, nodes = self:_selectionShareParent()
	if not parent or #nodes < 2 then
		return
	end
	local es = {}
	local bl, bt, br, bb = math.huge, math.huge, -math.huge, -math.huge
	for _, n in ipairs(nodes) do
		local e = scaleEdges(n)
		es[n] = e
		bl, bt = math.min(bl, e.left), math.min(bt, e.top)
		br, bb = math.max(br, e.right), math.max(bb, e.bottom)
	end
	local bcx, bcy = (bl + br) / 2, (bt + bb) / 2
	self:record()
	for _, n in ipairs(nodes) do
		local e = es[n]
		local leftScale, topScale
		if mode == "left" then
			leftScale = bl
		elseif mode == "right" then
			leftScale = br - e.w
		elseif mode == "hcenter" then
			leftScale = bcx - e.w / 2
		elseif mode == "top" then
			topScale = bt
		elseif mode == "bottom" then
			topScale = bb - e.h
		elseif mode == "vcenter" then
			topScale = bcy - e.h / 2
		end
		local xs = leftScale ~= nil and (leftScale + e.anc.X * e.w) or e.pos.X.Scale
		local ys = topScale ~= nil and (topScale + e.anc.Y * e.h) or e.pos.Y.Scale
		n.props.Position = UDim2.new(xs, e.pos.X.Offset, ys, e.pos.Y.Offset)
	end
	self:_emit("document")
end

function Store:distributeSelection(axis: string)
	local parent, nodes = self:_selectionShareParent()
	if not parent or #nodes < 3 then
		return
	end
	local es = {}
	for _, n in ipairs(nodes) do
		es[n] = scaleEdges(n)
	end
	local horizontal = axis == "x"
	table.sort(nodes, function(a, b)
		return (horizontal and es[a].left or es[a].top) < (horizontal and es[b].left or es[b].top)
	end)
	local spanLo, spanHi, total = math.huge, -math.huge, 0
	for _, n in ipairs(nodes) do
		local e = es[n]
		spanLo = math.min(spanLo, horizontal and e.left or e.top)
		spanHi = math.max(spanHi, horizontal and e.right or e.bottom)
		total += horizontal and e.w or e.h
	end
	local gap = (spanHi - spanLo - total) / (#nodes - 1)
	self:record()
	local cursor = spanLo
	for _, n in ipairs(nodes) do
		local e = es[n]
		if horizontal then
			n.props.Position = UDim2.new(cursor + e.anc.X * e.w, e.pos.X.Offset, e.pos.Y.Scale, e.pos.Y.Offset)
			cursor += e.w + gap
		else
			n.props.Position = UDim2.new(e.pos.X.Scale, e.pos.X.Offset, cursor + e.anc.Y * e.h, e.pos.Y.Offset)
			cursor += e.h + gap
		end
	end
	self:_emit("document")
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

-- Move several nodes under a new parent at `index` (nil = append), in document
-- order, as a single undo step. Skips nodes that would land in their own subtree.
-- Used by Layers drag-and-drop.
function Store:moveNodes(ids: { string }, newParentId: string, index: number?): boolean
	local newParent = self:getNode(newParentId)
	if not newParent or not Document.canHaveChildren(newParent) then
		return false
	end
	local valid = {}
	for _, id in ipairs(ids) do
		if id ~= newParentId and not Document.isAncestor(self.document, id, newParentId) then
			table.insert(valid, id)
		end
	end
	if #valid == 0 then
		return false
	end
	-- Stable order by current tree position so sequential insertion is predictable.
	local order = {}
	local i = 0
	Document.walk(self.document, function(n)
		i += 1
		order[n.id] = i
	end)
	table.sort(valid, function(a, b)
		return (order[a] or 0) < (order[b] or 0)
	end)

	self:record()
	local target = index
	for _, id in ipairs(valid) do
		local node, oldParent, oldIndex = Document.find(self.document, id)
		if node and oldParent then
			Document.removeById(self.document, id)
			local t = target
			-- Removing a node before the target within the same parent shifts it left.
			if t and oldParent.id == newParentId and oldIndex and oldIndex < t then
				t -= 1
			end
			Document.insert(newParent, node, t)
			if target then
				local realIndex = t or #newParent.children
				target = realIndex + 1
			end
		end
	end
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

-- Expand every ancestor of `id` so it is revealed in the Layers tree. Emits once
-- if anything actually changed. Used to follow canvas/keyboard selection.
function Store:revealNode(id: string): boolean
	local changed = false
	for _, anc in ipairs(Document.ancestorsOf(self.document, id)) do
		if not self.expanded[anc.id] then
			self.expanded[anc.id] = true
			changed = true
		end
	end
	if changed then
		self:_emit("view")
	end
	return changed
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
	self.selectionAnchor = nil
	self.context = doc.id
	self.hovered = nil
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
