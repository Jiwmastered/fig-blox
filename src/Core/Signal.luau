--!strict
-- Signal: a tiny event emitter used across the editor.
-- Connections return a handle with :Disconnect().

local Signal = {}
Signal.__index = Signal

export type Connection = {
	Disconnect: (self: Connection) -> (),
	Connected: boolean,
}

function Signal.new()
	return setmetatable({
		_handlers = {},
		_nextId = 0,
	}, Signal)
end

function Signal:Connect(fn: (...any) -> ())
	self._nextId += 1
	local id = self._nextId
	self._handlers[id] = fn

	local handlers = self._handlers
	local connection
	connection = {
		Connected = true,
		Disconnect = function()
			connection.Connected = false
			handlers[id] = nil
		end,
	}
	return connection
end

function Signal:Fire(...)
	-- Copy handlers so disconnecting during dispatch is safe.
	local snapshot = {}
	for _, fn in pairs(self._handlers) do
		table.insert(snapshot, fn)
	end
	for _, fn in ipairs(snapshot) do
		local ok, err = pcall(fn, ...)
		if not ok then
			warn("[FigBlox] signal handler error: " .. tostring(err))
		end
	end
end

function Signal:DisconnectAll()
	table.clear(self._handlers)
end

return Signal
