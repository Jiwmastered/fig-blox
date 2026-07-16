-- Toast: a transient, non-interactive message pill at the bottom-center of the
-- editor. Used for constraint feedback ("Width Hug → Fixed", "Auto layout controls
-- position…"). One message at a time; a new show() replaces the current one and
-- restarts the timer.

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)

local Toast = {}

local layer: Frame? = nil
local pill: Frame? = nil
local label: TextLabel? = nil
local generation = 0

-- App calls this on (re)build; the old pill died with the old layer.
function Toast.setLayer(frame: Frame)
	layer = frame
	pill = nil
end

local function build()
	local pal = Theme.palette()
	pill = Create("Frame", {
		Name = "Toast",
		BackgroundColor3 = pal.panelBg,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -40),
		AutomaticSize = Enum.AutomaticSize.XY,
		Size = UDim2.fromOffset(0, 0),
		Active = false,
		Visible = false,
		ZIndex = 380,
		Parent = layer,
		Children = {
			Widgets.corner(6),
			Widgets.stroke(pal.border, 1),
			Widgets.padding({ top = 6, bottom = 6, left = 12, right = 12 }),
		},
	})
	label = Create("TextLabel", {
		BackgroundTransparency = 1,
		FontFace = Theme.font.medium,
		TextSize = 12,
		TextColor3 = pal.text,
		AutomaticSize = Enum.AutomaticSize.XY,
		Size = UDim2.fromOffset(0, 0),
		Active = false,
		ZIndex = 381,
		Parent = pill,
	})
end

function Toast.show(text: string, duration: number?)
	if not layer then
		return
	end
	if not pill or pill.Parent ~= layer then
		build()
	end
	assert(pill and label)
	label.Text = text
	pill.Visible = true
	generation += 1
	local gen = generation
	task.delay(duration or 3, function()
		if generation == gen and pill then
			pill.Visible = false
		end
	end)
end

function Toast.hide()
	generation += 1
	if pill then
		pill.Visible = false
	end
end

return Toast
