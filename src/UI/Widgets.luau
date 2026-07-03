-- Widgets: themed, reusable UI building blocks for the plugin chrome.
-- Each builder reads Theme.palette() at construction time; panels rebuild when
-- the Studio theme changes. Builders return (rootInstance, controller?).

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Drag = require(FigBlox.UI.Drag)
local Icons = require(FigBlox.UI.Icons)
local CursorHint = require(FigBlox.UI.CursorHint)
local Keys = require(FigBlox.UI.Keys)
local Util = require(FigBlox.Core.Util)

local Widgets = {}

-- Layout helpers ---------------------------------------------------------

function Widgets.corner(radius: number)
	return Create("UICorner", { CornerRadius = UDim.new(0, radius or 4) })
end

function Widgets.stroke(color: Color3, thickness: number?)
	return Create("UIStroke", { Color = color, Thickness = thickness or 1 })
end

function Widgets.padding(p)
	if type(p) == "number" then
		return Create("UIPadding", {
			PaddingTop = UDim.new(0, p),
			PaddingBottom = UDim.new(0, p),
			PaddingLeft = UDim.new(0, p),
			PaddingRight = UDim.new(0, p),
		})
	end
	return Create("UIPadding", {
		PaddingTop = UDim.new(0, p.top or 0),
		PaddingBottom = UDim.new(0, p.bottom or 0),
		PaddingLeft = UDim.new(0, p.left or 0),
		PaddingRight = UDim.new(0, p.right or 0),
	})
end

function Widgets.vlist(padding: number?, align)
	return Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, padding or 0),
		HorizontalAlignment = align or Enum.HorizontalAlignment.Left,
	})
end

function Widgets.hlist(padding: number?, align)
	return Create("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, padding or 0),
		VerticalAlignment = align or Enum.VerticalAlignment.Center,
	})
end

-- Overlay & popups -------------------------------------------------------

local overlay: Instance? = nil
local activePopup: Instance? = nil

function Widgets.setOverlay(frame: Instance)
	overlay = frame
end

function Widgets.closePopups()
	if activePopup then
		activePopup:Destroy()
		activePopup = nil
	end
end

-- Show a floating panel under `trigger`. builder(panel, close).
function Widgets.popup(trigger: GuiObject, width: number, height: number, builder)
	Widgets.closePopups()
	if not overlay then
		return
	end
	local pal = Theme.palette()
	local backdrop = Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 500,
		Parent = overlay,
	})
	activePopup = backdrop

	local oAbs = (overlay :: any).AbsolutePosition
	local oSize = (overlay :: any).AbsoluteSize
	local tAbs = trigger.AbsolutePosition
	local tSize = trigger.AbsoluteSize
	local x = Util.clamp(tAbs.X - oAbs.X, 4, math.max(4, oSize.X - width - 4))
	local y = Util.clamp(tAbs.Y - oAbs.Y + tSize.Y + 2, 4, math.max(4, oSize.Y - height - 4))

	local panel = Create("Frame", {
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(width, height),
		BackgroundColor3 = pal.panelBg,
		-- Active so clicks on the panel background are sunk here and do not fall
		-- through to the backdrop (which would close the popup).
		Active = true,
		ZIndex = 501,
		Parent = backdrop,
		Children = { Widgets.corner(6), Widgets.stroke(pal.border, 1) },
	})

	local function close()
		Widgets.closePopups()
	end
	-- Close only on a press that lands OUTSIDE the panel. Don't rely on Active
	-- sinking: the backdrop's InputBegan also fires for presses over its own
	-- descendants (plain Active frames inside the panel don't sink them), so
	-- hit-test the press against the panel rect and ignore inside presses —
	-- that's what closed the color picker when clicking inside it.
	-- A short open guard ignores the very first input, so the same physical click
	-- that opened the popup can't immediately close it.
	local openedAt = os.clock()
	backdrop.InputBegan:Connect(function(input)
		if os.clock() - openedAt < 0.15 then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.MouseButton2
		then
			local p = input.Position
			local ap, as = panel.AbsolutePosition, panel.AbsoluteSize
			if Util.pointInRect(p.X, p.Y, ap.X, ap.Y, as.X, as.Y) then
				return
			end
			close()
		end
	end)
	builder(panel, close)
	return panel, close
end

-- A floating context menu anchored at an absolute widget-space point. Reuses the
-- popup overlay/backdrop machinery. items = array of
--   { label, shortcut?, onClick, enabled?, divider?, danger? }.
function Widgets.contextMenu(items, absX: number, absY: number)
	Widgets.closePopups()
	if not overlay then
		return
	end
	local pal = Theme.palette()
	local backdrop = Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 500,
		Parent = overlay,
	})
	activePopup = backdrop

	local rowH = Theme.metrics.fieldH + 4
	local width = 176
	local height = 8
	for _, it in ipairs(items) do
		height += it.divider and 7 or rowH
	end

	local oAbs = (overlay :: any).AbsolutePosition
	local oSize = (overlay :: any).AbsoluteSize
	local x = Util.clamp(absX - oAbs.X, 4, math.max(4, oSize.X - width - 4))
	local y = Util.clamp(absY - oAbs.Y, 4, math.max(4, oSize.Y - height - 4))

	local panel = Create("Frame", {
		Position = UDim2.fromOffset(x, y),
		Size = UDim2.fromOffset(width, height),
		BackgroundColor3 = pal.panelBg,
		Active = true,
		ZIndex = 501,
		Parent = backdrop,
		Children = { Widgets.corner(6), Widgets.stroke(pal.border, 1), Widgets.vlist(0), Widgets.padding(4) },
	})

	local function close()
		Widgets.closePopups()
	end
	backdrop.MouseButton1Click:Connect(close)
	backdrop.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			close()
		end
	end)

	for i, it in ipairs(items) do
		if it.divider then
			local slot = Create("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 7),
				LayoutOrder = i,
				ZIndex = 502,
				Parent = panel,
			})
			Create("Frame", {
				BackgroundColor3 = pal.divider,
				BorderSizePixel = 0,
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.fromScale(0, 0.5),
				Size = UDim2.new(1, 0, 0, 1),
				ZIndex = 502,
				Parent = slot,
			})
		else
			local enabled = it.enabled ~= false
			local item = Create("TextButton", {
				Text = "",
				AutoButtonColor = false,
				BackgroundColor3 = pal.itemHover,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, rowH),
				LayoutOrder = i,
				ZIndex = 502,
				Parent = panel,
				Children = { Widgets.corner(4), Widgets.padding({ left = 8, right = 8 }) },
			})
			Create("TextLabel", {
				Text = it.label,
				BackgroundTransparency = 1,
				FontFace = Theme.font.regular,
				TextSize = 13,
				TextColor3 = (not enabled) and pal.dimText or (it.danger and pal.danger or pal.text),
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, -52, 1, 0),
				ZIndex = 503,
				Parent = item,
			})
			if it.shortcut then
				Create("TextLabel", {
					Text = it.shortcut,
					BackgroundTransparency = 1,
					FontFace = Theme.font.regular,
					TextSize = 12,
					TextColor3 = pal.dimText,
					TextXAlignment = Enum.TextXAlignment.Right,
					AnchorPoint = Vector2.new(1, 0),
					Position = UDim2.fromScale(1, 0),
					Size = UDim2.new(0, 52, 1, 0),
					ZIndex = 503,
					Parent = item,
				})
			end
			if enabled then
				item.MouseEnter:Connect(function()
					item.BackgroundTransparency = 0
				end)
				item.MouseLeave:Connect(function()
					item.BackgroundTransparency = 1
				end)
				item.Activated:Connect(function()
					close()
					if it.onClick then
						it.onClick()
					end
				end)
			end
		end
	end
	return panel, close
end

-- A centered modal with a title, message and 1-3 buttons. buttons = { {text,
-- primary?, onClick} }. Dismisses on any button (and on backdrop click = first
-- non-primary / last button as cancel).
function Widgets.dialog(opts)
	Widgets.closePopups()
	if not overlay then
		return
	end
	local pal = Theme.palette()
	local backdrop = Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 600,
		Parent = overlay,
	})
	activePopup = backdrop
	local function close()
		Widgets.closePopups()
	end

	local buttons = opts.buttons or {}
	local panel = Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(300, 138),
		BackgroundColor3 = pal.panelBg,
		Active = true,
		ZIndex = 601,
		Parent = backdrop,
		Children = { Widgets.corner(8), Widgets.stroke(pal.border, 1), Widgets.padding(16) },
	})
	Create("TextLabel", {
		Text = opts.title or "",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 14,
		TextColor3 = pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, 0, 0, 20),
		ZIndex = 602,
		Parent = panel,
	})
	Create("TextLabel", {
		Text = opts.message or "",
		BackgroundTransparency = 1,
		FontFace = Theme.font.regular,
		TextSize = 12,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextWrapped = true,
		Position = UDim2.fromOffset(0, 24),
		Size = UDim2.new(1, 0, 0, 48),
		ZIndex = 602,
		Parent = panel,
	})
	local row = Create("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.fromScale(1, 1),
		Size = UDim2.new(1, 0, 0, Theme.metrics.fieldH + 6),
		ZIndex = 602,
		Parent = panel,
		Children = {
			Create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				HorizontalAlignment = Enum.HorizontalAlignment.Right,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				Padding = UDim.new(0, 6),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		},
	})
	for i, b in ipairs(buttons) do
		Widgets.button({
			text = b.text,
			primary = b.primary,
			parent = row,
			layoutOrder = i,
			size = UDim2.fromOffset(110, Theme.metrics.fieldH + 4),
			onClick = function()
				close()
				if b.onClick then
					b.onClick()
				end
			end,
		})
	end
	backdrop.MouseButton1Click:Connect(close)
	return panel
end

-- A centered modal shell with a title bar and an X button; the body is built by
-- opts.build(content, close). Unlike dialog, a backdrop click does NOT close it
-- (drag-heavy editors live inside — a drag slipping off the panel must not
-- destroy it); only the X or the builder's own buttons do.
function Widgets.modal(opts)
	Widgets.closePopups()
	if not overlay then
		return
	end
	local pal = Theme.palette()
	local backdrop = Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 600,
		Parent = overlay,
	})
	activePopup = backdrop
	local function close()
		Widgets.closePopups()
	end

	local titleH = 34
	local panel = Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(opts.width or 360, opts.height or 420),
		BackgroundColor3 = pal.panelBg,
		Active = true,
		ZIndex = 601,
		Parent = backdrop,
		Children = { Widgets.corner(8), Widgets.stroke(pal.border, 1) },
	})
	Create("TextLabel", {
		Text = opts.title or "",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 14,
		TextColor3 = pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Position = UDim2.fromOffset(14, 0),
		Size = UDim2.new(1, -60, 0, titleH),
		ZIndex = 602,
		Parent = panel,
	})
	local closeBtn = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 6),
		Size = UDim2.fromOffset(22, 22),
		ZIndex = 602,
		Parent = panel,
		Children = { Widgets.corner(4) },
	})
	for _, rot in ipairs({ 45, -45 }) do -- drawn X (no font glyphs)
		Create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.new(0.55, 0, 0, 1.6),
			BackgroundColor3 = pal.subText,
			BorderSizePixel = 0,
			Rotation = rot,
			ZIndex = 603,
			Parent = closeBtn,
		})
	end
	closeBtn.MouseEnter:Connect(function()
		closeBtn.BackgroundTransparency = 0
		closeBtn.BackgroundColor3 = pal.itemHover
	end)
	closeBtn.MouseLeave:Connect(function()
		closeBtn.BackgroundTransparency = 1
	end)
	closeBtn.Activated:Connect(close)
	Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, titleH),
		Size = UDim2.new(1, 0, 0, 1),
		ZIndex = 602,
		Parent = panel,
	})

	local content = Create("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, titleH + 1),
		Size = UDim2.new(1, 0, 1, -(titleH + 1)),
		ZIndex = 602,
		Parent = panel,
		Children = { Widgets.padding(12) },
	})
	if opts.build then
		opts.build(content, close)
	end
	return panel, close
end

-- A taller, scrollable info modal — used by the shortcuts/help panel. opts = {
--   title, footer?, sections = { { heading, rows = { { left, right } } } } }.
-- Closes on the Close button or a backdrop click.
function Widgets.helpModal(opts)
	Widgets.closePopups()
	if not overlay then
		return
	end
	local pal = Theme.palette()
	local backdrop = Create("TextButton", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.45,
		Text = "",
		AutoButtonColor = false,
		ZIndex = 600,
		Parent = overlay,
	})
	activePopup = backdrop
	local function close()
		Widgets.closePopups()
	end

	local panel = Create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(420, 460),
		BackgroundColor3 = pal.panelBg,
		Active = true,
		ZIndex = 601,
		Parent = backdrop,
		Children = { Widgets.corner(8), Widgets.stroke(pal.border, 1) },
	})
	Create("TextLabel", {
		Text = opts.title or "Keyboard shortcuts",
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 15,
		TextColor3 = pal.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Position = UDim2.fromOffset(16, 12),
		Size = UDim2.new(1, -32, 0, 22),
		ZIndex = 602,
		Parent = panel,
	})
	if opts.footer then
		Create("TextLabel", {
			Text = opts.footer,
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 11,
			TextColor3 = pal.dimText,
			TextXAlignment = Enum.TextXAlignment.Right,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromOffset(0, 14),
			Size = UDim2.new(1, -16, 0, 18),
			ZIndex = 602,
			Parent = panel,
		})
	end

	local scroller = Create("ScrollingFrame", {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = pal.scrollbar,
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		Position = UDim2.fromOffset(16, 42),
		Size = UDim2.new(1, -28, 1, -90),
		ZIndex = 602,
		Parent = panel,
		Children = { Widgets.vlist(3), Widgets.padding({ right = 8, bottom = 6 }) },
	})

	local order = 0
	local function nextOrder()
		order += 1
		return order
	end
	for _, section in ipairs(opts.sections or {}) do
		Create("TextLabel", {
			Text = string.upper(section.heading or ""),
			BackgroundTransparency = 1,
			FontFace = Theme.font.bold,
			TextSize = 11,
			TextColor3 = pal.subText,
			TextXAlignment = Enum.TextXAlignment.Left,
			Size = UDim2.new(1, 0, 0, 20),
			LayoutOrder = nextOrder(),
			ZIndex = 603,
			Parent = scroller,
		})
		for _, r in ipairs(section.rows or {}) do
			local row = Create("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 18),
				LayoutOrder = nextOrder(),
				ZIndex = 603,
				Parent = scroller,
			})
			Create("TextLabel", {
				Text = r[1] or "",
				BackgroundTransparency = 1,
				FontFace = Theme.font.medium,
				TextSize = 12,
				TextColor3 = pal.text,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(0.42, 0, 1, 0),
				ZIndex = 603,
				Parent = row,
			})
			Create("TextLabel", {
				Text = r[2] or "",
				BackgroundTransparency = 1,
				FontFace = Theme.font.regular,
				TextSize = 12,
				TextColor3 = pal.subText,
				TextXAlignment = Enum.TextXAlignment.Left,
				Position = UDim2.fromScale(0.42, 0),
				Size = UDim2.new(0.58, 0, 1, 0),
				ZIndex = 603,
				Parent = row,
			})
		end
	end

	local closeBtn = Widgets.button({
		text = "Close",
		primary = true,
		parent = panel,
		size = UDim2.fromOffset(90, Theme.metrics.fieldH + 4),
		onClick = close,
	})
	closeBtn.AnchorPoint = Vector2.new(1, 1)
	closeBtn.Position = UDim2.new(1, -16, 1, -12)
	closeBtn.ZIndex = 603
	backdrop.MouseButton1Click:Connect(close)
	return panel
end

-- Text -------------------------------------------------------------------

function Widgets.label(text: string, opts)
	opts = opts or {}
	local pal = Theme.palette()
	return Create("TextLabel", {
		Text = text,
		BackgroundTransparency = 1,
		FontFace = opts.font or Theme.font.regular,
		TextSize = opts.textSize or 13,
		TextColor3 = opts.color or pal.text,
		TextXAlignment = opts.align or Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = opts.size or UDim2.new(1, 0, 1, 0),
		LayoutOrder = opts.layoutOrder or 0,
		ZIndex = opts.zIndex or 1,
	})
end

-- Buttons ----------------------------------------------------------------

function Widgets.button(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local base = opts.primary and pal.accent or pal.button
	local hover = opts.primary and pal.accent:Lerp(Color3.new(1, 1, 1), 0.12) or pal.buttonHover
	local txtColor = opts.primary and pal.accentText or pal.buttonText

	local btn = Create("TextButton", {
		Text = opts.text or "",
		FontFace = opts.font or Theme.font.medium,
		TextSize = opts.textSize or 13,
		TextColor3 = txtColor,
		AutoButtonColor = false,
		BackgroundColor3 = base,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH + 4),
		LayoutOrder = opts.layoutOrder or 0,
		ZIndex = opts.zIndex or 1,
		Children = { Widgets.corner(opts.radius or 5) },
	})
	if opts.stroke then
		Widgets.stroke(pal.border, 1).Parent = btn
	end

	btn.MouseEnter:Connect(function()
		btn.BackgroundColor3 = hover
	end)
	btn.MouseLeave:Connect(function()
		btn.BackgroundColor3 = base
	end)
	if opts.onClick then
		btn.Activated:Connect(opts.onClick)
	end
	if opts.parent then
		btn.Parent = opts.parent
	end
	return btn
end

-- A compact square icon button (glyph). Returns (button, setActive).
function Widgets.iconButton(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local size = opts.size or Theme.metrics.headerH - 8
	local active = opts.active == true

	local btn = Create("TextButton", {
		Text = (not opts.icon) and (opts.glyph or "") or "",
		FontFace = Theme.font.medium,
		TextSize = opts.textSize or 16,
		TextColor3 = pal.text,
		AutoButtonColor = false,
		BackgroundColor3 = active and pal.selected or pal.button,
		BackgroundTransparency = (opts.flat and not active) and 1 or 0,
		Size = UDim2.fromOffset(size, size),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.corner(5) },
	})
	if opts.icon then
		local iconColor = opts.iconColor or (active and pal.selectedText or pal.text)
		opts.icon(iconColor).Parent = btn
	end

	local function refresh(isActive)
		active = isActive
		btn.BackgroundColor3 = active and pal.selected or pal.button
		btn.BackgroundTransparency = (opts.flat and not active) and 1 or 0
	end

	btn.MouseEnter:Connect(function()
		if not active then
			btn.BackgroundColor3 = pal.buttonHover
			btn.BackgroundTransparency = 0
		end
	end)
	btn.MouseLeave:Connect(function()
		refresh(active)
	end)
	if opts.onClick then
		btn.Activated:Connect(opts.onClick)
	end
	if opts.parent then
		btn.Parent = opts.parent
	end
	return btn, refresh
end

-- Figma-style number scrubbing: drag horizontally on `hotspot` to adjust a
-- value. opts = { value(): number, apply(number), onBegin?, onEnd?, step?
-- (units per pixel, default 1), min?, max? }. Shift ×10s the step. Shows the
-- scrub cursor hint on hover.
function Widgets.bindScrub(hotspot: GuiObject, opts)
	CursorHint.bind(hotspot, "scrub")
	hotspot.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		local startX = input.Position.X
		local startV = opts.value() or 0
		local step = opts.step or 1
		local began = false -- begin (undo point) lazily on the first real move
		Drag.begin(input, function(pos)
			if pos.X == startX and not began then
				return
			end
			if not began then
				began = true
				if opts.onBegin then
					opts.onBegin()
				end
			end
			local mult = Keys.shift() and 10 or 1
			local v = startV + (pos.X - startX) * step * mult
			-- Snap to the step grid so 1px drags produce clean values.
			v = math.floor(v / step + 0.5) * step
			if opts.min then
				v = math.max(opts.min, v)
			end
			if opts.max then
				v = math.min(opts.max, v)
			end
			opts.apply(v)
		end, function()
			if began and opts.onEnd then
				opts.onEnd()
			end
		end)
	end)
end

-- Text input. Returns (frame, controller{ set, get }).
-- opts.scrub (for numeric fields) = { onBegin?, onEnd?, step?, min?, max? }:
-- adds an invisible strip on the input's left edge that scrubs the number and
-- feeds each change through onCommit (Figma's drag-on-the-field-edge).
function Widgets.textInput(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local box = Create("TextBox", {
		Text = opts.text or "",
		PlaceholderText = opts.placeholder or "",
		PlaceholderColor3 = pal.dimText,
		FontFace = opts.font or Theme.font.regular,
		TextSize = opts.textSize or 13,
		TextColor3 = pal.text,
		TextXAlignment = opts.align or Enum.TextXAlignment.Left,
		ClearTextOnFocus = false,
		BackgroundColor3 = pal.inputBg,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Children = {
			Widgets.corner(4),
			Widgets.stroke(pal.inputBorder, 1),
			Widgets.padding({ left = 6, right = 6 }),
		},
	})

	local lastCommitted = box.Text
	local function commit(enter)
		if box.Text ~= lastCommitted then
			lastCommitted = box.Text
			if opts.onCommit then
				opts.onCommit(box.Text, enter)
			end
		end
	end
	box.Focused:Connect(function()
		if opts.onFocus then
			opts.onFocus()
		end
	end)
	box.FocusLost:Connect(function(enterPressed)
		commit(enterPressed)
	end)

	local controller = {
		set = function(text: string)
			lastCommitted = text
			box.Text = text
		end,
		get = function()
			return box.Text
		end,
		box = box,
	}

	if opts.scrub then
		local s = opts.scrub
		local strip = Create("TextButton", {
			Name = "ScrubStrip",
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(-6, 0), -- cancel the box's left padding
			Size = UDim2.new(0, 12, 1, 0),
			ZIndex = box.ZIndex + 1,
			Parent = box,
		})
		Widgets.bindScrub(strip, {
			value = function()
				return tonumber(box.Text) or 0
			end,
			apply = function(v)
				local text = Util.fmt(v)
				controller.set(text)
				if opts.onCommit then
					opts.onCommit(text)
				end
			end,
			onBegin = s.onBegin,
			onEnd = s.onEnd,
			step = s.step,
			min = s.min,
			max = s.max,
		})
	end

	if opts.parent then
		box.Parent = opts.parent
	end
	return box, controller
end

-- Checkbox / toggle. Returns (frame, setValue).
function Widgets.checkbox(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local value = opts.value == true
	local box = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = value and pal.accent or pal.inputBg,
		Size = UDim2.fromOffset(16, 16),
		LayoutOrder = opts.layoutOrder or 0,
		Children = {
			Widgets.corner(4),
			Widgets.stroke(pal.inputBorder, 1),
		},
	})
	local check = Icons.check(pal.accentText)
	check.Name = "Check"
	check.Visible = value
	check.Parent = box
	local function set(v)
		value = v
		box.BackgroundColor3 = value and pal.accent or pal.inputBg
		check.Visible = value
	end
	box.Activated:Connect(function()
		set(not value)
		if opts.onChange then
			opts.onChange(value)
		end
	end)
	if opts.parent then
		box.Parent = opts.parent
	end
	return box, set
end

-- Dropdown. options = { {text=, value=}, ... }. Returns (button, setValue).
function Widgets.dropdown(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local options = opts.options or {}
	local current = opts.value

	local function labelFor(value)
		for _, o in ipairs(options) do
			if o.value == value then
				return o.text
			end
		end
		return tostring(value)
	end

	local btn = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.inputBg,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Children = {
			Widgets.corner(4),
			Widgets.stroke(pal.inputBorder, 1),
			Widgets.padding({ left = 6, right = 4 }),
			Create("TextLabel", {
				Name = "Value",
				Text = labelFor(current),
				BackgroundTransparency = 1,
				FontFace = Theme.font.regular,
				TextSize = 13,
				TextColor3 = pal.text,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Size = UDim2.new(1, -14, 1, 0),
			}),
		},
	})
	do
		local chev = Icons.chevronDown(pal.subText)
		chev.Size = UDim2.fromOffset(12, 12)
		chev.AnchorPoint = Vector2.new(1, 0.5)
		chev.Position = UDim2.new(1, 0, 0.5, 0)
		chev.Parent = btn
	end
	-- Optional leading icon (e.g. the constraint axis glyph), shifts the value text.
	if opts.icon then
		local ic = opts.icon(pal.subText)
		ic.Size = UDim2.fromOffset(13, 13)
		ic.AnchorPoint = Vector2.new(0, 0.5)
		ic.Position = UDim2.new(0, 0, 0.5, 0)
		ic.Parent = btn
		local lbl = btn:FindFirstChild("Value") :: TextLabel
		if lbl then
			lbl.Position = UDim2.fromOffset(18, 0)
			lbl.Size = UDim2.new(1, -32, 1, 0)
		end
	end

	local function set(value)
		current = value
		local lbl = btn:FindFirstChild("Value") :: TextLabel
		if lbl then
			lbl.Text = labelFor(value)
		end
	end

	btn.Activated:Connect(function()
		local rowH = Theme.metrics.fieldH + 2
		local height = math.min(#options * rowH + 8, 220)
		Widgets.popup(btn, math.max(btn.AbsoluteSize.X, 120), height, function(panel)
			local scroller = Create("ScrollingFrame", {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				ScrollBarThickness = 4,
				CanvasSize = UDim2.fromScale(0, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ZIndex = 502,
				Parent = panel,
				Children = { Widgets.vlist(2), Widgets.padding(4) },
			})
			for i, o in ipairs(options) do
				local item = Create("TextButton", {
					Text = o.text,
					FontFace = Theme.font.regular,
					TextSize = 13,
					TextColor3 = pal.text,
					TextXAlignment = Enum.TextXAlignment.Left,
					AutoButtonColor = false,
					BackgroundColor3 = pal.itemHover,
					BackgroundTransparency = (o.value == current) and 0 or 1,
					Size = UDim2.new(1, 0, 0, rowH),
					LayoutOrder = i,
					ZIndex = 503,
					Parent = scroller, -- was missing: options were created but never shown
					Children = { Widgets.corner(4), Widgets.padding({ left = 6 }) },
				})
				item.MouseEnter:Connect(function()
					item.BackgroundTransparency = 0
				end)
				item.MouseLeave:Connect(function()
					item.BackgroundTransparency = (o.value == current) and 0 or 1
				end)
				item.Activated:Connect(function()
					set(o.value)
					Widgets.closePopups()
					if opts.onChange then
						opts.onChange(o.value)
					end
				end)
			end
		end)
	end)

	if opts.parent then
		btn.Parent = opts.parent
	end
	return btn, set
end

-- Segmented control: a pill of mutually-exclusive options laid out horizontally,
-- one active. options = { { value, text } }. Returns (frame, setValue).
function Widgets.segmented(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local options = opts.options or {}
	local current = opts.value
	local buttons = {}

	local frame = Create("Frame", {
		BackgroundColor3 = pal.inputBg,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Children = {
			Widgets.corner(5),
			Widgets.stroke(pal.inputBorder, 1),
			Create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		},
	})

	local function repaint()
		for _, b in ipairs(buttons) do
			local active = b.value == current
			b.btn.BackgroundColor3 = active and pal.selected or pal.inputBg
			b.btn.BackgroundTransparency = active and 0 or 1
			b.btn.TextColor3 = active and pal.selectedText or pal.subText
		end
	end

	local n = math.max(1, #options)
	for i, o in ipairs(options) do
		local btn = Create("TextButton", {
			Text = o.text or tostring(o.value),
			FontFace = Theme.font.medium,
			TextSize = 12,
			TextColor3 = pal.subText,
			AutoButtonColor = false,
			BackgroundColor3 = pal.inputBg,
			BackgroundTransparency = 1,
			Size = UDim2.new(1 / n, 0, 1, 0),
			LayoutOrder = i,
			Parent = frame,
			Children = { Widgets.corner(4) },
		})
		table.insert(buttons, { value = o.value, btn = btn })
		btn.Activated:Connect(function()
			current = o.value
			repaint()
			if opts.onChange then
				opts.onChange(o.value)
			end
		end)
	end
	repaint()

	local function set(value)
		current = value
		repaint()
	end
	if opts.parent then
		frame.Parent = opts.parent
	end
	return frame, set
end

-- A 3x3 alignment picker (Figma auto-layout alignment). h ∈ Left/Center/Right,
-- v ∈ Top/Center/Bottom (Enum *names*). onChange(h, v). Returns (frame, setValue).
function Widgets.alignGrid(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local hNames = { "Left", "Center", "Right" }
	local vNames = { "Top", "Center", "Bottom" }
	local curH, curV = opts.h or "Left", opts.v or "Top"

	local size = opts.size or 54
	local frame = Create("Frame", {
		BackgroundColor3 = pal.inputBg,
		Size = UDim2.fromOffset(size, size),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.corner(5), Widgets.stroke(pal.inputBorder, 1) },
	})

	local cells = {}
	local function repaint()
		for _, cell in ipairs(cells) do
			local active = cell.h == curH and cell.v == curV
			cell.dot.BackgroundColor3 = active and pal.accent or pal.dimText
			cell.dot.Size = active and UDim2.fromOffset(9, 9) or UDim2.fromOffset(4, 4)
			cell.dot.BackgroundTransparency = active and 0 or 0.4
		end
	end

	local pad = 6
	local span = size - pad * 2
	for r = 1, 3 do
		for col = 1, 3 do
			local cx = pad + (col - 0.5) * span / 3
			local cy = pad + (r - 0.5) * span / 3
			local btn = Create("TextButton", {
				Text = "",
				AutoButtonColor = false,
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(cx, cy),
				Size = UDim2.fromOffset(span / 3, span / 3),
				Parent = frame,
			})
			local dot = Create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(4, 4),
				BackgroundColor3 = pal.dimText,
				BackgroundTransparency = 0.4,
				BorderSizePixel = 0,
				Parent = btn,
				Children = { Widgets.corner(99) },
			})
			local h, v = hNames[col], vNames[r]
			table.insert(cells, { h = h, v = v, dot = dot })
			btn.Activated:Connect(function()
				curH, curV = h, v
				repaint()
				if opts.onChange then
					opts.onChange(h, v)
				end
			end)
		end
	end
	repaint()

	local function set(h, v)
		curH, curV = h or curH, v or curV
		repaint()
	end
	if opts.parent then
		frame.Parent = opts.parent
	end
	return frame, set
end

-- The Figma constraint pad: a box with four edge "pins". Clicking a pin toggles
-- that edge; a single pinned edge = left/right/top/bottom, both = stretch, none =
-- center. onChange(axis, mode) with axis "h"/"v". Returns (frame, setValue(h,v)).
function Widgets.constraintPad(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local w, h = opts.width or 88, opts.height or 64
	local boxW, boxH = 22, 16
	local cx, cy = w / 2, h / 2

	local frame = Create("Frame", {
		BackgroundColor3 = pal.inputBg,
		Size = UDim2.fromOffset(w, h),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.corner(5), Widgets.stroke(pal.inputBorder, 1) },
	})
	Create("Frame", { -- the "object" in the middle
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(boxW, boxH),
		BackgroundColor3 = pal.subText,
		BackgroundTransparency = 0.55,
		BorderSizePixel = 0,
		Parent = frame,
		Children = { Widgets.corner(3) },
	})

	local state = { left = false, right = false, top = false, bottom = false }
	local function applyModes(hMode, vMode)
		state.left = hMode == "left" or hMode == "stretch"
		state.right = hMode == "right" or hMode == "stretch"
		state.top = vMode == "top" or vMode == "stretch"
		state.bottom = vMode == "bottom" or vMode == "stretch"
	end
	applyModes(opts.h or "left", opts.v or "top")

	local pins = {}
	local function repaint()
		for side, line in pairs(pins) do
			line.BackgroundColor3 = state[side] and pal.accent or pal.dimText
			line.BackgroundTransparency = state[side] and 0 or 0.45
		end
	end

	-- side -> { line geometry, hit-zone geometry } (non-overlapping +-shaped zones)
	local geom = {
		left = { line = { 7, cy - 1, (cx - boxW / 2) - 9, 2 }, zone = { 0, cy - 12, cx - boxW / 2, 24 } },
		right = { line = { cx + boxW / 2 + 2, cy - 1, (cx - boxW / 2) - 9, 2 }, zone = { cx + boxW / 2, cy - 12, cx - boxW / 2, 24 } },
		top = { line = { cx - 1, 7, 2, (cy - boxH / 2) - 9 }, zone = { cx - 12, 0, 24, cy - boxH / 2 } },
		bottom = { line = { cx - 1, cy + boxH / 2 + 2, 2, (cy - boxH / 2) - 9 }, zone = { cx - 12, cy + boxH / 2, 24, cy - boxH / 2 } },
	}
	for _, side in ipairs({ "left", "right", "top", "bottom" }) do
		local g = geom[side]
		local line = Create("Frame", {
			Position = UDim2.fromOffset(g.line[1], g.line[2]),
			Size = UDim2.fromOffset(g.line[3], g.line[4]),
			BorderSizePixel = 0,
			Parent = frame,
			Children = { Widgets.corner(1) },
		})
		pins[side] = line
		local zone = Create("TextButton", {
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(g.zone[1], g.zone[2]),
			Size = UDim2.fromOffset(g.zone[3], g.zone[4]),
			Parent = frame,
		})
		zone.Activated:Connect(function()
			state[side] = not state[side]
			local axis = (side == "left" or side == "right") and "h" or "v"
			local mode
			if axis == "h" then
				mode = (state.left and state.right) and "stretch" or (state.left and "left") or (state.right and "right") or "center"
			else
				mode = (state.top and state.bottom) and "stretch" or (state.top and "top") or (state.bottom and "bottom") or "center"
			end
			repaint()
			if opts.onChange then
				opts.onChange(axis, mode)
			end
		end)
	end
	repaint()

	local function set(hMode, vMode)
		applyModes(hMode or "center", vMode or "center")
		repaint()
	end
	if opts.parent then
		frame.Parent = opts.parent
	end
	return frame, set
end

-- Horizontal slider. Returns (frame, setValue).
function Widgets.slider(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local min = opts.min or 0
	local max = opts.max or 1
	local value = Util.clamp(opts.value or min, min, max)

	local track = Create("Frame", {
		BackgroundColor3 = pal.inputBg,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.corner(4), Widgets.stroke(pal.inputBorder, 1) },
	})
	local fill = Create("Frame", {
		BackgroundColor3 = pal.accent,
		BorderSizePixel = 0,
		Size = UDim2.fromScale((value - min) / (max - min), 1),
		Parent = track,
		Children = { Widgets.corner(4) },
	})

	local function setVisual(v)
		value = Util.clamp(v, min, max)
		fill.Size = UDim2.fromScale((value - min) / (max - min), 1)
	end

	local function setFromX(px)
		local rel = (px - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X)
		local v = min + Util.clamp(rel, 0, 1) * (max - min)
		if opts.step then
			v = math.floor(v / opts.step + 0.5) * opts.step
		end
		setVisual(v)
		if opts.onChange then
			opts.onChange(value)
		end
	end

	track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			if opts.onBegin then
				opts.onBegin()
			end
			setFromX(input.Position.X)
			Drag.begin(input, function(pos)
				setFromX(pos.X)
			end, function()
				if opts.onEnd then
					opts.onEnd()
				end
			end)
		end
	end)

	local function set(v)
		setVisual(v)
	end
	if opts.parent then
		track.Parent = opts.parent
	end
	return track, set
end

-- A color swatch button. Returns (button, setColor).
function Widgets.swatch(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local color = opts.color or Color3.new(1, 1, 1)
	local btn = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = color,
		Size = opts.size or UDim2.new(1, 0, 0, Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.corner(4), Widgets.stroke(pal.inputBorder, 1) },
	})
	local function set(c)
		color = c
		btn.BackgroundColor3 = c
	end
	if opts.onClick then
		btn.Activated:Connect(opts.onClick)
	end
	if opts.parent then
		btn.Parent = opts.parent
	end
	return btn, set
end

-- Collapsible section. Returns { root, content, setExpanded }.
function Widgets.section(title: string, opts)
	opts = opts or {}
	local pal = Theme.palette()
	local expanded = opts.expanded ~= false

	local root = Create("Frame", {
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
		LayoutOrder = opts.layoutOrder or 0,
		Children = { Widgets.vlist(0) },
	})

	local header = Create("TextButton", {
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = pal.headerBg,
		BackgroundTransparency = 0.4,
		Size = UDim2.new(1, 0, 0, Theme.metrics.sectionH),
		LayoutOrder = 0,
		Parent = root,
		Children = {
			Widgets.padding({ left = 8, right = 8 }),
			Widgets.hlist(6),
		},
	})
	local arrowSlot = Create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(12, Theme.metrics.sectionH),
		LayoutOrder = 0,
		Parent = header,
	})
	local function drawArrow()
		arrowSlot:ClearAllChildren()
		local icon = expanded and Icons.chevronDown(pal.subText) or Icons.chevronRight(pal.subText)
		icon.Parent = arrowSlot
	end
	drawArrow()
	Create("TextLabel", {
		Text = string.upper(title),
		BackgroundTransparency = 1,
		FontFace = Theme.font.bold,
		TextSize = 11,
		TextColor3 = pal.subText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, -16, 1, 0),
		LayoutOrder = 1,
		Parent = header,
	})

	local content = Create("Frame", {
		BackgroundTransparency = 1,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
		Visible = expanded,
		LayoutOrder = 1,
		Parent = root,
		Children = {
			Widgets.vlist(Theme.metrics.smallPad),
			Widgets.padding({ top = 6, bottom = 8, left = 8, right = 8 }),
		},
	})

	local function setExpanded(v)
		expanded = v
		content.Visible = v
		drawArrow()
	end
	header.Activated:Connect(function()
		setExpanded(not expanded)
	end)

	if opts.parent then
		root.Parent = opts.parent
	end
	return { root = root, content = content, header = header, setExpanded = setExpanded }
end

-- A labelled property row: fixed-width label on the left, control area on the right.
function Widgets.row(labelText: string, opts)
	opts = opts or {}
	local pal = Theme.palette()
	local row = Create("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, opts.height or Theme.metrics.fieldH),
		LayoutOrder = opts.layoutOrder or 0,
		Parent = opts.parent,
	})
	local labelW = opts.labelWidth or 64
	if labelText and labelText ~= "" then
		Create("TextLabel", {
			Text = labelText,
			BackgroundTransparency = 1,
			FontFace = Theme.font.regular,
			TextSize = 12,
			TextColor3 = pal.subText,
			TextXAlignment = Enum.TextXAlignment.Left,
			Size = UDim2.new(0, labelW, 1, 0),
			Parent = row,
		})
	else
		labelW = 0
	end
	local control = Create("Frame", {
		Name = "Control",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(labelW, 0),
		Size = UDim2.new(1, -labelW, 1, 0),
		Parent = row,
		Children = { Widgets.hlist(opts.gap or 4) },
	})
	return row, control
end

function Widgets.separator(layoutOrder)
	local pal = Theme.palette()
	return Create("Frame", {
		BackgroundColor3 = pal.divider,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 1),
		LayoutOrder = layoutOrder or 0,
	})
end

function Widgets.scroller(opts)
	opts = opts or {}
	local pal = Theme.palette()
	return Create("ScrollingFrame", {
		BackgroundTransparency = opts.bgTransparency or 1,
		BackgroundColor3 = opts.bg or pal.panelBg,
		BorderSizePixel = 0,
		-- Sink clicks so empty panel space never falls through to the canvas (which
		-- would clear the selection).
		Active = true,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = pal.scrollbar,
		CanvasSize = UDim2.fromScale(0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		Size = opts.size or UDim2.fromScale(1, 1),
		Parent = opts.parent,
	})
end

return Widgets
