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
local Util = require(script.Parent.Util)

local Store = {}
Store.__index = Store

-- "Copy properties" carries appearance/style only (never layout/transform/name).
-- Pasting applies just the props the target kind actually supports (its defaults),
-- mirroring Figma's "apply any properties supported by that layer".
local STYLE_PROPS = {
	BackgroundColor3 = true, BackgroundTransparency = true, BorderSizePixel = true, BorderColor3 = true,
	TextColor3 = true, TextSize = true, FontFace = true, TextXAlignment = true, TextYAlignment = true,
	TextWrapped = true, TextScaled = true, RichText = true, TextTransparency = true,
	ImageColor3 = true, ImageTransparency = true, ScaleType = true,
}
-- Appearance modifiers copied with the properties (corner / stroke / gradient).
local STYLE_MODIFIERS = { UICorner = true, UIStroke = true, UIGradient = true }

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
	self.notice = Signal.new() -- transient user-facing messages (constraint feedback)
	self._clipboard = nil :: { any }? -- copied node subtrees (in-session)
	self._measured = {} :: { [string]: Vector2 } -- live rendered size (design px), for AutomaticSize/Hug
	self.expanded[self.document.id] = true
	return self
end

function Store:subscribe(fn: (string) -> ())
	return self.changed:Connect(fn)
end

function Store:_emit(tag: string)
	self.changed:Fire(tag)
end

-- Post a transient user-facing notice (e.g. "Width Hug → Fixed" when a manual
-- resize overrides a sizing rule). The App shows these as a toast; the Store
-- itself stays UI-free.
function Store:notify(message: string)
	self.notice:Fire(message)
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

-- Selection model (Figma): every level is a boundary. A plain click selects the
-- direct child of the entered scope (`self.context`) on the hit path — top-level
-- object by default. Double-click enters that child (context = it) and selects
-- one level deeper. Ctrl-click bypasses this entirely (Canvas selects the
-- deepest hit directly).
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

	-- If the context isn't on this path (clicked outside the entered scope), reset.
	local ctxIdx = indexOf(self.context)
	if not ctxIdx then
		self.context = root.id
		ctxIdx = 1
	end

	-- Double-click drills one level: enter the child this click would select,
	-- provided the hit continues deeper inside it.
	if opts.double and ctxIdx + 1 < #path then
		self.context = path[ctxIdx + 1].id
		ctxIdx += 1
	end

	if ctxIdx < #path then
		return path[ctxIdx + 1].id
	end
	return deepestId
end

-- Read-only version (for hover): same scope logic, no context mutation.
function Store:peekClick(deepestId: string): string
	local root = self.document
	local path = Document.pathTo(root, deepestId)
	if not path or #path == 0 then
		return deepestId
	end
	local ctxIdx = 1
	for i, n in ipairs(path) do
		if n.id == self.context then
			ctxIdx = i
		end
	end
	if ctxIdx < #path then
		return path[ctxIdx + 1].id
	end
	return deepestId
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
-- of a continuous gesture like a drag). No-op while a gesture is open (see
-- beginGesture) so a scrub/drag that funnels through record-per-commit paths
-- still collapses into a single undo step.
function Store:record()
	if (self._gestureDepth or 0) > 0 then
		return
	end
	self.history:snapshot(self.document)
end

-- Open/close a continuous gesture (number scrubbing, bulk edits, etc): records
-- once at the start, then suppresses every further record() until the matching
-- endGesture. Nests (a scrub tick may itself wrap a bulk write in a gesture).
function Store:beginGesture()
	if (self._gestureDepth or 0) == 0 then
		self:record()
	end
	self._gestureDepth = (self._gestureDepth or 0) + 1
end

function Store:endGesture()
	self._gestureDepth = math.max(0, (self._gestureDepth or 0) - 1)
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

-- Copy/paste PROPERTIES (Figma's Ctrl+Alt+C / Ctrl+Alt+V): grabs the primary's
-- appearance (style props + corner/stroke/gradient modifiers), separate from the
-- node clipboard used by Ctrl+C/V.
function Store:copyProperties()
	local node = self:primary()
	if not node then
		return
	end
	local props = {}
	for k, v in pairs(node.props) do
		if STYLE_PROPS[k] then
			props[k] = v
		end
	end
	local mods = {}
	for _, c in ipairs(node.children) do
		if STYLE_MODIFIERS[c.className] then
			table.insert(mods, Document.clone(c))
		end
	end
	self._propClipboard = { props = props, mods = mods }
end

function Store:hasPropertyClipboard(): boolean
	return self._propClipboard ~= nil
end

-- Apply copied properties to every selected node, keeping only the props that node's
-- kind supports, and replacing its appearance modifiers with the copied ones.
function Store:pasteProperties()
	local clip = self._propClipboard
	if not clip or #self.selection == 0 then
		return
	end
	self:record()
	for _, id in ipairs(self.selection) do
		local node = self:getNode(id)
		if node then
			local def = NodeTypes.get(node.kind)
			local defaults = def and def.defaults() or {}
			for k, v in pairs(clip.props) do
				if defaults[k] ~= nil or node.props[k] ~= nil then
					node.props[k] = v
				end
			end
			for i = #node.children, 1, -1 do
				if STYLE_MODIFIERS[node.children[i].className] then
					table.remove(node.children, i)
				end
			end
			for _, m in ipairs(clip.mods) do
				table.insert(node.children, Document.cloneFresh(m))
			end
		end
	end
	self:_emit("document")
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
	group.isGroup = true -- a selection boundary: click selects it, double-click drills in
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

-- Reorder a node among its NON-modifier siblings — i.e. its position in an
-- auto-layout parent (renderer/exporter drive LayoutOrder from child order). `dir`
-- is "first" | "prev" | "next" | "last". Records one undo step.
function Store:moveLayoutOrder(id: string, dir: string)
	local node, parent, index = Document.find(self.document, id)
	if not (node and parent and index) then
		return
	end
	local reals = {} -- raw child indices of the layout items (skip modifiers)
	for i, c in ipairs(parent.children) do
		if not Document.isModifier(c) then
			table.insert(reals, i)
		end
	end
	local pos
	for p, i in ipairs(reals) do
		if i == index then
			pos = p
		end
	end
	if not pos or #reals < 2 then
		return
	end
	local target = pos
	if dir == "first" then
		target = 1
	elseif dir == "prev" then
		target = pos - 1
	elseif dir == "next" then
		target = pos + 1
	elseif dir == "last" then
		target = #reals
	end
	target = math.clamp(target, 1, #reals)
	if target == pos then
		return
	end
	self:action(function()
		table.remove(parent.children, index)
		-- Re-resolve the raw insertion slot for the wanted position among the items
		-- that remain (modifier positions shift when the node is pulled out).
		local reals2 = {}
		for i, c in ipairs(parent.children) do
			if not Document.isModifier(c) then
				table.insert(reals2, i)
			end
		end
		local insertRaw
		if target <= #reals2 then
			insertRaw = reals2[target]
		else
			insertRaw = (reals2[#reals2] or 0) + 1
		end
		table.insert(parent.children, insertRaw, node)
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

-- Set a property WITHOUT notifying subscribers. Used inside continuous gestures
-- (canvas move / resize / rotate) where the driver updates the affected instance
-- and handles directly, then calls flush() once on release to refresh the panels.
-- record() must already have been called once to capture the pre-gesture state.
function Store:setPropQuiet(id: string, name: string, value: any)
	local node = self:getNode(id)
	if not node then
		return
	end
	node.props[name] = value
end

-- Notify subscribers after a batch of quiet writes (end of a live gesture).
-- Does not record history (the gesture's record() already did).
function Store:flush(tag: string?)
	self:_emit(tag or "document")
end

-- Bulk edit: set one property on EVERY selected node under a single undo entry.
-- `filter(node)` optionally restricts which nodes are written (e.g. text-only).
function Store:setPropOnSelection(name: string, value: any, filter: ((any) -> boolean)?)
	if #self.selection == 0 then
		return
	end
	self:record()
	self:setPropOnSelectionLive(name, value, filter)
end

-- Live variant for continuous gestures (color picker / slider drags): the
-- caller records once via onBegin; this just writes + emits.
function Store:setPropOnSelectionLive(name: string, value: any, filter: ((any) -> boolean)?)
	for _, id in ipairs(self.selection) do
		local node = self:getNode(id)
		if node and node ~= self.document and (not filter or filter(node)) then
			node.props[name] = value
		end
	end
	self:_emit("document")
end

-- Convert a node to another kind (Frame ⇄ Text ⇄ Button ⇄ Image …): swaps the
-- kind/className and fills in the new kind's default props for anything the
-- node doesn't already have — geometry, shared style and children are kept.
-- Roblox ignores props the new class doesn't support (renderer applies via
-- pcall), so no cleanup pass is needed. Records one entry.
function Store:convertNode(id: string, kind: string)
	local node = self:getNode(id)
	local def = NodeTypes.get(kind)
	if not node or node == self.document or not def or def.isModifier or def.isRoot then
		return
	end
	if node.kind == kind then
		return
	end
	self:record()
	local wasDefaultName = false
	local oldDef = NodeTypes.get(node.kind)
	if oldDef and node.name == (oldDef.display or node.kind) then
		wasDefaultName = true
	end
	node.kind = kind
	node.className = def.className
	if wasDefaultName then
		node.name = def.display or kind
	end
	for k, v in pairs(def.defaults()) do
		if node.props[k] == nil then
			node.props[k] = v
		end
	end
	self:_emit("document")
	self:_emit("selection") -- className change ⇒ inspector + layers rebuild
end

-- Write several properties under a single undo entry (e.g. both alignment axes
-- from the 3x3 grid, or a flex mode + ratio).
function Store:setProps(id: string, values: { [string]: any })
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	for k, v in pairs(values) do
		node.props[k] = v
	end
	self:_emit("document")
end

-- Switch a node's fill between solid color and gradient (a UIGradient modifier).
-- Image fill was removed: Roblox frames have no image fill, and the old className-
-- swap to ImageLabel/ImageButton orphaned children and crashed ("Parent is locked").
-- Choosing solid/gradient on an imported image node also reverts it to a frame/button.
-- Records one undo entry.
function Store:setFillType(id: string, fillType: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	-- Revert an imported image class back to a frame/button so the derived fill type
	-- actually changes (ImageLabel→Frame, ImageButton→Button).
	if node.className == "ImageLabel" then
		node.className, node.kind = "Frame", "Frame"
		node.props.Image = nil
	elseif node.className == "ImageButton" then
		node.className, node.kind = "TextButton", "Button"
		node.props.Image = nil
	end
	-- One fill type at a time: drop any gradient unless gradient was chosen.
	if fillType ~= "gradient" then
		for i = #node.children, 1, -1 do
			if node.children[i].className == "UIGradient" then
				table.remove(node.children, i)
			end
		end
	end
	if fillType == "gradient" then
		if not self:getModifier(id, "UIGradient") then
			table.insert(node.children, Document.createNode("UIGradient"))
		end
	end
	self:_emit("document")
	self:_emit("selection") -- className/modifier change ⇒ inspector + layers rebuild
end

-- Apply a Figma constraint on one axis, mapping it to Roblox AnchorPoint + scale/
-- offset so the layer resizes correctly when the parent resizes — while keeping its
-- CURRENT on-canvas placement (computed from design px). axis = "h" | "v".
--   left/top    : fixed offset from the near edge   (anchor 0,   pos = px from edge)
--   right/bottom: fixed offset from the far edge    (anchor 1,   pos.Scale 1)
--   center      : fixed offset from the center      (anchor .5,  pos.Scale .5)
--   scale       : size + pos as a % of the parent   (pure Scale)
--   stretch     : fixed margins on both edges       (Size.Scale 1, grows with parent)
function Store:setConstraint(id: string, axis: string, mode: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	-- Remember the chosen mode on the node: moves/resizes rewrite offsets, which
	-- would otherwise make the mode un-derivable (the inspector would show it
	-- "changing"), and gestures re-apply it from here when they finish.
	node.constraints = node.constraints or {}
	node.constraints[axis] = mode
	self:_applyConstraintQuiet(node, axis, mode)
	self:_emit("document")
end

-- Re-solve a node's stored constraints from its current design rect. Called at
-- the end of a move/resize gesture so e.g. a "scale" or "center" constraint is
-- re-normalized instead of drifting into a scale+offset hybrid. Quiet: the
-- gesture already recorded and will flush.
function Store:reapplyConstraints(id: string)
	local node = self:getNode(id)
	if not node or not node.constraints then
		return
	end
	for _, axis in ipairs({ "h", "v" }) do
		local mode = node.constraints[axis]
		if mode then
			self:_applyConstraintQuiet(node, axis, mode)
		end
	end
end

function Store:_applyConstraintQuiet(node, axis: string, mode: string)
	local id = node.id
	local root = self.document
	local pd = Document.parentDesignSize(root, id)
	local ds = Document.designSize(root, id)
	local tl = Document.designTopLeft(root, id)
	local pos = node.props.Position or UDim2.new()
	local size = node.props.Size or UDim2.new()
	local anc = node.props.AnchorPoint or Vector2.new(0, 0)

	-- Solve one axis; returns the new (anchor, posScale, posOffset, sizeScale, sizeOffset).
	-- Position pins (left/right/center) FREEZE the size to fixed px on that axis (scale
	-- 0, offset = current design size) so it doesn't grow/shrink when the parent does —
	-- a leftover Size.Scale is exactly what would make a "Left"-pinned object resize.
	local function solve(parentSpan: number, span: number, near: number)
		parentSpan = math.max(1, parentSpan)
		if mode == "left" or mode == "top" then
			return 0, 0, Util.round(near), 0, Util.round(span)
		elseif mode == "right" or mode == "bottom" then
			return 1, 1, Util.round(near + span - parentSpan), 0, Util.round(span)
		elseif mode == "center" then
			return 0.5, 0.5, Util.round(near + span / 2 - parentSpan / 2), 0, Util.round(span)
		elseif mode == "scale" then
			return 0, Util.round(near / parentSpan, 4), 0, Util.round(span / parentSpan, 4), 0
		elseif mode == "stretch" then
			return 0, 0, Util.round(near), 1, Util.round(span - parentSpan)
		end
		return nil
	end

	if axis == "h" then
		local a, ps, po, ss, so = solve(pd.X, ds.X, tl.X)
		if a ~= nil then
			anc = Vector2.new(a, anc.Y)
			pos = UDim2.new(ps, po, pos.Y.Scale, pos.Y.Offset)
			size = UDim2.new(ss, so, size.Y.Scale, size.Y.Offset)
		end
	else
		local a, ps, po, ss, so = solve(pd.Y, ds.Y, tl.Y)
		if a ~= nil then
			anc = Vector2.new(anc.X, a)
			pos = UDim2.new(pos.X.Scale, pos.X.Offset, ps, po)
			size = UDim2.new(size.X.Scale, size.X.Offset, ss, so)
		end
	end
	node.props.AnchorPoint = anc
	node.props.Position = pos
	node.props.Size = size
end

-- Best-effort flip within the parent: mirror the node's position + anchor across
-- the parent centerline on one axis ("h" | "v"). Roblox has no content flip, so
-- this mirrors placement (useful for symmetric layouts). Records one entry.
function Store:flipNode(id: string, axis: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	local pos = node.props.Position or UDim2.new()
	local anc = node.props.AnchorPoint or Vector2.new(0, 0)
	if axis == "h" then
		node.props.AnchorPoint = Vector2.new(1 - anc.X, anc.Y)
		node.props.Position = UDim2.new(1 - pos.X.Scale, -pos.X.Offset, pos.Y.Scale, pos.Y.Offset)
	else
		node.props.AnchorPoint = Vector2.new(anc.X, 1 - anc.Y)
		node.props.Position = UDim2.new(pos.X.Scale, pos.X.Offset, 1 - pos.Y.Scale, -pos.Y.Offset)
	end
	self:_emit("document")
end

-- True if any non-modifier child of `node` is set to Fill on `axis` ("x" | "y").
-- Fill on the layout's primary axis = a UIFlexItem; on the cross axis (or with no
-- layout) = Size.Scale ~1. Used to enforce the parent-hug / child-fill exclusion.
function Store:_anyChildFills(node, axis: string): boolean
	local list = self:getModifier(node.id, "UIListLayout")
	local primaryAxis = nil
	if list then
		primaryAxis = (list.props.FillDirection == Enum.FillDirection.Horizontal) and "x" or "y"
	end
	for _, child in ipairs(node.children) do
		if not Document.isModifier(child) then
			if axis == primaryAxis then
				local flex = nil
				for _, c in ipairs(child.children) do
					if c.className == "UIFlexItem" then
						flex = c
						break
					end
				end
				if flex and flex.props.FlexMode == Enum.UIFlexMode.Fill then
					return true
				end
			else
				local s = child.props.Size or UDim2.new()
				local scale = (axis == "x") and s.X.Scale or s.Y.Scale
				if scale >= 0.999 then
					return true
				end
			end
		end
	end
	return false
end

-- Convert one or both axes to a Fixed pixel size (clearing Hug/AutomaticSize and any
-- Fill: UIFlexItem on the primary axis, Size.Scale on the cross axis), baking in the
-- given pixel size on the cleared axes. Used when the user manually drags a resize
-- handle — Figma turns a Hug/Fill object Fixed the moment you resize it by hand, so
-- the explicit size doesn't silently fight the auto/fill rule. Mutates quietly (the
-- caller's resize gesture already recorded history and will flush).
function Store:setAxesFixedQuiet(id: string, clearX: boolean, clearY: boolean, px: Vector2)
	local node = self:getNode(id)
	if not node then
		return
	end
	local auto = node.props.AutomaticSize or Enum.AutomaticSize.None
	local hugX = (auto == Enum.AutomaticSize.X or auto == Enum.AutomaticSize.XY) and not clearX
	local hugY = (auto == Enum.AutomaticSize.Y or auto == Enum.AutomaticSize.XY) and not clearY
	node.props.AutomaticSize = (hugX and hugY and Enum.AutomaticSize.XY)
		or (hugX and Enum.AutomaticSize.X)
		or (hugY and Enum.AutomaticSize.Y)
		or Enum.AutomaticSize.None

	local size = node.props.Size or UDim2.new()
	local sx, ox, sy, oy = size.X.Scale, size.X.Offset, size.Y.Scale, size.Y.Offset
	if clearX then
		sx, ox = 0, math.floor(px.X + 0.5)
	end
	if clearY then
		sy, oy = 0, math.floor(px.Y + 0.5)
	end
	node.props.Size = UDim2.new(sx, ox, sy, oy)

	-- Drop a UIFlexItem (fill on the parent's primary axis) when its axis was cleared.
	local parent = self:getParent(id)
	local list = parent and self:getModifier(parent.id, "UIListLayout")
	if list then
		local primaryAxis = (list.props.FillDirection == Enum.FillDirection.Horizontal) and "x" or "y"
		if (primaryAxis == "x" and clearX) or (primaryAxis == "y" and clearY) then
			for i = #node.children, 1, -1 do
				if node.children[i].className == "UIFlexItem" then
					table.remove(node.children, i)
				end
			end
		end
	end
end

-- Set a single axis's sizing mode (Figma Fixed / Hug / Fill). axis = "x" | "y".
--   fixed: a pixel size (Scale 0, Offset = current design px), no AutomaticSize.
--   hug:   AutomaticSize on that axis (frame/text shrinks to its contents).
--   fill:  on the parent auto-layout's PRIMARY axis -> UIFlexItem grow; on the cross
--          axis (or with no layout parent) -> Size.Scale = 1 (stretch to parent).
function Store:setDimensionSizing(id: string, axis: string, mode: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	-- Eligibility rules (see canHug/canFill):
	--   Fill only applies inside an auto-layout (UIListLayout) parent.
	--   Hug only applies to text or a container that actually has children.
	-- Anything else falls back to Fixed instead of producing a broken state.
	local axisName = (axis == "x") and "Width" or "Height"
	if mode == "fill" and not self:canFill(id) then
		mode = "fixed"
		self:notify("Fill needs an auto-layout parent — " .. axisName .. " set to Fixed")
	end
	if mode == "hug" and not self:canHug(id) then
		mode = "fixed"
		self:notify("Hug needs text or children — " .. axisName .. " set to Fixed")
	end
	-- Figma rule (mutual exclusion): a frame can't Hug an axis while one of its
	-- children Fills that same axis. If asked to hug an axis a child already fills,
	-- fall back to Fixed so we never end up in the broken "parent hug + child fill" state.
	if mode == "hug" and self:_anyChildFills(node, axis) then
		mode = "fixed"
		self:notify("A child Fills this axis — " .. axisName .. " set to Fixed")
	end
	local size = node.props.Size or UDim2.new()
	local ds = Document.designSize(self.document, id)
	local auto = node.props.AutomaticSize or Enum.AutomaticSize.None
	local hugX = auto == Enum.AutomaticSize.X or auto == Enum.AutomaticSize.XY
	local hugY = auto == Enum.AutomaticSize.Y or auto == Enum.AutomaticSize.XY
	if axis == "x" then
		hugX = mode == "hug"
	else
		hugY = mode == "hug"
	end

	-- Text wraps automatically when its width is constrained (Fixed/Fill); auto-width
	-- (Hug on X) must not wrap. Mirrors setTextSizing so the two controls stay in sync.
	if node.className == "TextLabel" or node.className == "TextButton" or node.className == "TextBox" then
		if axis == "x" then
			node.props.TextWrapped = (mode ~= "hug")
		end
	end
	node.props.AutomaticSize = (hugX and hugY and Enum.AutomaticSize.XY)
		or (hugX and Enum.AutomaticSize.X)
		or (hugY and Enum.AutomaticSize.Y)
		or Enum.AutomaticSize.None

	local parent = self:getParent(id)
	local listLayout = parent and self:getModifier(parent.id, "UIListLayout")
	local primaryAxis = nil
	if listLayout then
		primaryAxis = (listLayout.props.FillDirection == Enum.FillDirection.Horizontal) and "x" or "y"
	end

	-- New Size component on this axis.
	local sc, off
	if mode == "fill" and primaryAxis == axis then
		sc, off = 0, math.floor((axis == "x" and ds.X or ds.Y) + 0.5) -- flex drives the size
	elseif mode == "fill" then
		sc, off = 1, 0 -- cross axis / no layout: stretch to parent
	elseif mode == "hug" then
		sc, off = 0, 0 -- true hug: offset 0 so AutomaticSize shrinks to content (no minimum)
	else -- fixed
		sc, off = 0, math.floor((axis == "x" and ds.X or ds.Y) + 0.5)
	end
	if axis == "x" then
		size = UDim2.new(sc, off, size.Y.Scale, size.Y.Offset)
	else
		size = UDim2.new(size.X.Scale, size.X.Offset, sc, off)
	end
	node.props.Size = size

	-- Figma rule: a child set to Fill forces its parent off Hug on that axis (they're
	-- mutually exclusive; child wins). Bake the parent to a Fixed px size on that axis
	-- using its measured (rendered) size so it doesn't collapse.
	if mode == "fill" then
		local parent = self:getParent(id)
		if parent and parent ~= self.document then
			local pAuto = parent.props.AutomaticSize or Enum.AutomaticSize.None
			local pHugX = pAuto == Enum.AutomaticSize.X or pAuto == Enum.AutomaticSize.XY
			local pHugY = pAuto == Enum.AutomaticSize.Y or pAuto == Enum.AutomaticSize.XY
			if (axis == "x" and pHugX) or (axis == "y" and pHugY) then
				local pEff = self:effectiveSize(parent.id)
				local pSize = parent.props.Size or UDim2.new()
				if axis == "x" then
					pHugX = false
					parent.props.Size = UDim2.new(0, math.floor(pEff.X + 0.5), pSize.Y.Scale, pSize.Y.Offset)
				else
					pHugY = false
					parent.props.Size = UDim2.new(pSize.X.Scale, pSize.X.Offset, 0, math.floor(pEff.Y + 0.5))
				end
				parent.props.AutomaticSize = (pHugX and pHugY and Enum.AutomaticSize.XY)
					or (pHugX and Enum.AutomaticSize.X)
					or (pHugY and Enum.AutomaticSize.Y)
					or Enum.AutomaticSize.None
				self:notify(('"%s" %s Hug → Fixed (a child now Fills it)'):format(parent.name, string.lower(axisName)))
			end
		end
	end

	-- UIFlexItem (one per element, on the parent's main axis) only when filling primary.
	if primaryAxis == axis then
		if mode == "fill" then
			local flex = self:getModifier(id, "UIFlexItem")
			if not flex then
				flex = Document.createNode("UIFlexItem")
				table.insert(node.children, flex)
			end
			flex.props.FlexMode = Enum.UIFlexMode.Fill
		else
			for i = #node.children, 1, -1 do
				if node.children[i].className == "UIFlexItem" then
					table.remove(node.children, i)
				end
			end
		end
	end
	self:_emit("document")
	self:_emit("selection")
end

-- Set per-side padding offsets (any subset). Auto-creates the UIPadding modifier on
-- first non-zero value and removes it when all sides return to 0. Records one entry.
function Store:setPadding(id: string, updates: { [string]: number })
	local node = self:getNode(id)
	if not node then
		return
	end
	local sides = { "PaddingTop", "PaddingBottom", "PaddingLeft", "PaddingRight" }
	local mod = self:getModifier(id, "UIPadding")
	local final = {}
	for _, s in ipairs(sides) do
		local v = mod and mod.props[s]
		final[s] = (typeof(v) == "UDim" and v.Offset) or 0
	end
	for s, v in pairs(updates) do
		final[s] = v
	end
	local needed = false
	for _, s in ipairs(sides) do
		if final[s] ~= 0 then
			needed = true
		end
	end
	self:record()
	if needed then
		if not mod then
			mod = Document.createNode("UIPadding")
			table.insert(node.children, mod)
		end
		for _, s in ipairs(sides) do
			mod.props[s] = UDim.new(0, final[s])
		end
	elseif mod then
		for i = #node.children, 1, -1 do
			if node.children[i].className == "UIPadding" then
				table.remove(node.children, i)
			end
		end
	end
	self:_emit("document")
	self:_emit("selection")
end

-- Figma text resizing mode → Roblox AutomaticSize + TextWrapped.
--   auto_width : box grows to the text on one line (no wrap)  -> AutomaticSize XY, wrap off
--   auto_height: fixed width, height fits the wrapped text     -> AutomaticSize Y,  wrap on
--   fixed      : both fixed; text wraps and can overflow/clip  -> AutomaticSize None, wrap on
-- "fixed" bakes the current measured size so the box doesn't jump. Records one entry.
function Store:setTextSizing(id: string, mode: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:record()
	-- Roblox AutomaticSize treats the stored Size as a *minimum*, so an axis won't
	-- visibly shrink to its content unless we also zero that axis's Size offset (this
	-- is why "nothing changed" until the size was re-toggled). Zero the auto axes.
	local size = node.props.Size or UDim2.new()
	if mode == "auto_width" then
		node.props.AutomaticSize = Enum.AutomaticSize.XY
		node.props.TextWrapped = false
		node.props.Size = UDim2.new(0, 0, 0, 0)
	elseif mode == "auto_height" then
		node.props.AutomaticSize = Enum.AutomaticSize.Y
		node.props.TextWrapped = true
		node.props.Size = UDim2.new(size.X.Scale, size.X.Offset, 0, 0)
	else -- fixed
		local m = self._measured[id]
		if m then
			node.props.Size = UDim2.fromOffset(math.floor(m.X + 0.5), math.floor(m.Y + 0.5))
		end
		node.props.AutomaticSize = Enum.AutomaticSize.None
		node.props.TextWrapped = true
	end
	if mode ~= "fixed" then
		-- TextScaled sizes the TEXT to fit the box; auto resizing sizes the BOX to
		-- fit the text. Together they feed back into each other, so auto wins.
		node.props.TextScaled = false
	end
	self:_emit("document")
	self:_emit("selection")
end

-- Toggle TextScaled with the auto-resize conflict handled: turning it on forces
-- Fixed sizing (baking the current measured size so the box doesn't jump) and
-- wraps the text, since TextScaled needs a fixed box to scale into.
function Store:setTextScaled(id: string, on: boolean)
	local node = self:getNode(id)
	if not node then
		return
	end
	self:beginGesture()
	if on and (node.props.AutomaticSize or Enum.AutomaticSize.None) ~= Enum.AutomaticSize.None then
		self:setTextSizing(id, "fixed")
	end
	node.props.TextScaled = on
	if on then
		node.props.TextWrapped = true
	end
	self:endGesture()
	self:_emit("document")
end

-- True when a node's on-canvas position is owned by its parent's auto layout
-- (UIListLayout / UIGridLayout) rather than by its own Position property.
function Store:isLayoutPositioned(id: string): boolean
	local parent = self:getParent(id)
	if not parent then
		return false
	end
	return (self:getModifier(parent.id, "UIListLayout") or self:getModifier(parent.id, "UIGridLayout")) ~= nil
end

-- The current sizing mode of one axis, shared by the inspector dropdown and the
-- canvas constraint tip. axis = "x" | "y". Returns "fixed" | "hug" | "fill" | "scale":
--   hug   AutomaticSize drives the axis
--   fill  a UIFlexItem on the parent layout's primary axis, or Size.Scale ~1 (stretch)
--   scale a fractional Size.Scale (responsive % of the parent)
--   fixed everything else (a pixel size)
function Store:dimensionMode(id: string, axis: string): string
	local node = self:getNode(id)
	if not node then
		return "fixed"
	end
	local auto = node.props.AutomaticSize or Enum.AutomaticSize.None
	if
		(axis == "x" and (auto == Enum.AutomaticSize.X or auto == Enum.AutomaticSize.XY))
		or (axis == "y" and (auto == Enum.AutomaticSize.Y or auto == Enum.AutomaticSize.XY))
	then
		return "hug"
	end
	local parent = self:getParent(id)
	local list = parent and self:getModifier(parent.id, "UIListLayout")
	local primaryAxis = list and ((list.props.FillDirection == Enum.FillDirection.Horizontal) and "x" or "y") or nil
	if primaryAxis == axis and self:getModifier(id, "UIFlexItem") then
		return "fill"
	end
	local size = node.props.Size or UDim2.new()
	local scale = (axis == "x") and size.X.Scale or size.Y.Scale
	if scale >= 0.999 then
		return "fill"
	elseif scale > 0.001 then
		return "scale"
	end
	return "fixed"
end

-- Whether a node may use Hug (AutomaticSize) sizing: text always hugs its content;
-- a container only hugs if it actually has (non-modifier) children to hug.
function Store:canHug(id: string): boolean
	local node = self:getNode(id)
	if not node then
		return false
	end
	if node.className == "TextLabel" or node.className == "TextButton" or node.className == "TextBox" then
		return true
	end
	for _, c in ipairs(node.children) do
		if not Document.isModifier(c) then
			return true
		end
	end
	return false
end

-- Whether a node may use Fill sizing: only when its parent is an auto-layout frame
-- (has a UIListLayout) — Fill = flex-grow on the primary axis / stretch on the cross.
function Store:canFill(id: string): boolean
	local parent = self:getParent(id)
	if not parent or parent == self.document then
		return false
	end
	return self:getModifier(parent.id, "UIListLayout") ~= nil
end

-- Figma's Shift+A. On a single container frame it toggles auto layout in place
-- (adding it makes the frame Hug its contents with a little padding). On multiple
-- objects, or a single non-container, it wraps the selection in a NEW auto-layout
-- frame (vertical, Hug sizing, padding) and reparents the items inside it.
function Store:applyAutoLayout()
	local nodes = self:getSelectedNodes()
	if #nodes == 0 then
		return
	end
	-- Single container: toggle auto layout in place.
	if #nodes == 1 and Document.canHaveChildren(nodes[1]) then
		local node = nodes[1]
		if self:getModifier(node.id, "UIListLayout") or self:getModifier(node.id, "UIGridLayout") then
			self:setLayoutFlow(node.id, "none") -- toggle off
			return
		end
		self:record()
		local list = Document.createNode("UIListLayout")
		list.props.FillDirection = Enum.FillDirection.Vertical
		list.props.Padding = UDim.new(0, 8)
		table.insert(node.children, list)
		if not self:getModifier(node.id, "UIPadding") then
			table.insert(node.children, Document.createNode("UIPadding")) -- defaults to 8 each side
		end
		-- Hug contents (offset 0 so AutomaticSize shrinks to fit).
		node.props.AutomaticSize = Enum.AutomaticSize.XY
		node.props.Size = UDim2.new(0, 0, 0, 0)
		self.expanded[node.id] = true
		self:_emit("document")
		self:_emit("selection")
		return
	end
	-- Otherwise wrap the selection in a new auto-layout frame.
	self:_wrapInAutoLayout(nodes)
end

-- Build a new vertical auto-layout frame (Hug + padding) around `nodes`, reparenting
-- them inside it. Requires the nodes to share a parent (like grouping). The frame is
-- positioned at the selection's top-left so it lands roughly in place; the children
-- are then arranged by the list layout. Records one undo entry.
function Store:_wrapInAutoLayout(nodes)
	local parent
	local entries = {}
	local minX, minY = math.huge, math.huge
	for _, node in ipairs(nodes) do
		local found, p, idx = Document.find(self.document, node.id)
		if not (found and p and idx) or Document.isModifier(node) then
			return
		end
		if not parent then
			parent = p
		elseif p ~= parent then
			return -- mixed parents not supported
		end
		table.insert(entries, { node = node, index = idx })
		local tl = Document.designTopLeft(self.document, node.id)
		minX, minY = math.min(minX, tl.X), math.min(minY, tl.Y)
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
	local frame = Document.createNode("Frame")
	frame.name = "Auto layout"
	frame.props.BackgroundTransparency = 1
	frame.props.AnchorPoint = Vector2.new(0, 0)
	frame.props.Position = UDim2.fromOffset(Util.round(minX), Util.round(minY))
	frame.props.AutomaticSize = Enum.AutomaticSize.XY
	frame.props.Size = UDim2.new(0, 0, 0, 0)
	frame.props.ClipsDescendants = false
	local list = Document.createNode("UIListLayout")
	list.props.FillDirection = Enum.FillDirection.Vertical
	list.props.Padding = UDim.new(0, 8)
	table.insert(frame.children, list)
	table.insert(frame.children, Document.createNode("UIPadding")) -- 8 each side
	for _, entry in ipairs(entries) do
		table.insert(frame.children, entry.node)
	end
	Document.insert(parent, frame, insertIndex)
	self.expanded[frame.id] = true
	self.selection = { frame.id }
	self.selectionAnchor = frame.id
	self:_emit("document")
	self:_emit("selection")
end

-- Toggle a (vertical) auto-layout on a container — Figma's Shift+A (legacy single-node
-- form; the selection-aware version is applyAutoLayout).
function Store:toggleAutoLayout(id: string?)
	if not id then
		return
	end
	local node = self:getNode(id)
	if not node or not Document.canHaveChildren(node) then
		return
	end
	if self:getModifier(id, "UIListLayout") or self:getModifier(id, "UIGridLayout") then
		self:setLayoutFlow(id, "none")
	else
		self:setLayoutFlow(id, "vertical")
	end
end

-- Set a container's auto-layout flow: none / horizontal / vertical / grid. Vertical
-- and horizontal share a UIListLayout (FillDirection); grid uses a UIGridLayout. The
-- two layout classes are mutually exclusive. Records one entry.
function Store:setLayoutFlow(id: string, flow: string)
	local node = self:getNode(id)
	if not node or not Document.canHaveChildren(node) then
		return
	end
	local function removeMod(className)
		for i = #node.children, 1, -1 do
			if node.children[i].className == className then
				table.remove(node.children, i)
			end
		end
	end
	self:record()
	if flow == "none" then
		removeMod("UIListLayout")
		removeMod("UIGridLayout")
	elseif flow == "grid" then
		removeMod("UIListLayout")
		if not self:getModifier(id, "UIGridLayout") then
			table.insert(node.children, Document.createNode("UIGridLayout"))
		end
	else -- horizontal | vertical
		removeMod("UIGridLayout")
		local list = self:getModifier(id, "UIListLayout")
		if not list then
			list = Document.createNode("UIListLayout")
			table.insert(node.children, list)
		end
		list.props.FillDirection = (flow == "horizontal") and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical
	end
	self.expanded[id] = true
	self:_emit("document")
	self:_emit("selection") -- layout class change ⇒ inspector rebuild
end

-- Set how a node sizes inside its auto-layout parent (Figma Fixed / Fill / Grow)
-- via a UIFlexItem modifier. Only meaningful when the parent has a UIListLayout.
function Store:setFlex(id: string, mode: string)
	local node = self:getNode(id)
	if not node then
		return
	end
	if mode == "fixed" then
		self:removeModifier(id, "UIFlexItem") -- records + emits if present
		return
	end
	local mod = self:getModifier(id, "UIFlexItem")
	self:record()
	if not mod then
		mod = Document.createNode("UIFlexItem")
		table.insert(node.children, mod)
	end
	if mode == "fill" then
		mod.props.FlexMode = Enum.UIFlexMode.Fill
	elseif mode == "grow" then
		mod.props.FlexMode = Enum.UIFlexMode.Grow
		mod.props.GrowRatio = 1
	end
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

function Store:getGuiType(): string
	return self.document.guiType or "ScreenGui"
end

-- Convert the whole document to pixel offsets (keeps placement, drops Scale).
function Store:bakeToOffset()
	self:record()
	Document.bakeToOffset(self.document)
	self:_emit("document")
end

-- Container-specific properties seeded when switching the document's GUI type.
local GUI_TYPE_DEFAULTS = {
	ScreenGui = {
		ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets,
		IgnoreGuiInset = false,
		DisplayOrder = 0,
		ResetOnSpawn = false,
		ClipToDeviceSafeArea = true,
	},
	SurfaceGui = {
		Face = Enum.NormalId.Front,
		SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud,
		PixelsPerStud = 50,
		AlwaysOnTop = false,
		LightInfluence = 0,
	},
	BillboardGui = {
		Size = UDim2.fromOffset(400, 200),
		StudsOffset = Vector3.new(0, 2, 0),
		MaxDistance = 100,
		AlwaysOnTop = false,
		LightInfluence = 0,
	},
}

-- Switch the document's export container (ScreenGui / SurfaceGui / BillboardGui),
-- seeding any missing type-specific properties. Records one undo entry.
function Store:setGuiType(guiType: string)
	self:record()
	self.document.guiType = guiType
	for k, v in pairs(GUI_TYPE_DEFAULTS[guiType] or {}) do
		if self.document.props[k] == nil then
			self.document.props[k] = v
		end
	end
	self:_emit("document")
	self:_emit("selection") -- the inspector shows different props per type
end

-- The canvas reports each node's rendered size here (design px) after every render,
-- so Hug/AutomaticSize nodes — whose stored Size doesn't reflect their real size —
-- can still be measured by the inspector and the conflict resolver.
function Store:setMeasured(id: string, size: Vector2)
	self._measured[id] = size
end

-- A node's size in design px, using the measured (rendered) size on any axis driven
-- by AutomaticSize, and the stored design size elsewhere.
function Store:effectiveSize(id: string): Vector2
	local ds = Document.designSize(self.document, id)
	local node = self:getNode(id)
	local m = self._measured[id]
	if not node or not m then
		return ds
	end
	local auto = node.props.AutomaticSize or Enum.AutomaticSize.None
	local autoX = auto == Enum.AutomaticSize.X or auto == Enum.AutomaticSize.XY
	local autoY = auto == Enum.AutomaticSize.Y or auto == Enum.AutomaticSize.XY
	return Vector2.new(autoX and m.X or ds.X, autoY and m.Y or ds.Y)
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
