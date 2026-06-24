-- Create: a tiny declarative Instance.new wrapper.
--
--   Create("Frame", {
--     Size = UDim2.fromScale(1, 1),
--     Parent = someParent,           -- applied last
--     Children = { Create("UICorner", {}) },
--   })
--
-- Special keys: `Children` (array parented in order) and `Parent` (set last so
-- the instance is fully configured before it enters the tree).

local function Create(className: string, props: { [string]: any }?)
	local inst = Instance.new(className)
	props = props or {}

	local children = props.Children
	local parent = props.Parent
	props.Children = nil
	props.Parent = nil

	for key, value in pairs(props) do
		(inst :: any)[key] = value
	end

	if children then
		for _, child in ipairs(children) do
			child.Parent = inst
		end
	end

	if parent then
		inst.Parent = parent
	end

	-- Restore the table the caller passed (avoid surprising mutation).
	props.Children = children
	props.Parent = parent
	return inst
end

return Create
