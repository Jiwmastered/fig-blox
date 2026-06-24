-- History: snapshot-based undo/redo.
--
-- Callers snapshot the document BEFORE a logical change (via Store:record()).
-- A continuous interaction (drag, resize, typing) records once at the start so
-- the whole gesture collapses into a single undo step.

local Document = require(script.Parent.Document)

local History = {}
History.__index = History

function History.new(limit: number?)
	return setmetatable({
		undoStack = {},
		redoStack = {},
		limit = limit or 200,
	}, History)
end

-- Record the current document state as an undo point and clear the redo stack.
function History:snapshot(document)
	table.insert(self.undoStack, Document.clone(document))
	if #self.undoStack > self.limit then
		table.remove(self.undoStack, 1)
	end
	table.clear(self.redoStack)
end

function History:canUndo(): boolean
	return #self.undoStack > 0
end

function History:canRedo(): boolean
	return #self.redoStack > 0
end

-- Returns the previous document (and pushes `current` onto the redo stack), or nil.
function History:undo(current)
	local prev = table.remove(self.undoStack)
	if not prev then
		return nil
	end
	table.insert(self.redoStack, Document.clone(current))
	return prev
end

-- Returns the next document (and pushes `current` onto the undo stack), or nil.
function History:redo(current)
	local nxt = table.remove(self.redoStack)
	if not nxt then
		return nil
	end
	table.insert(self.undoStack, Document.clone(current))
	return nxt
end

function History:clear()
	table.clear(self.undoStack)
	table.clear(self.redoStack)
end

return History
