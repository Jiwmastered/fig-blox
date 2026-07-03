-- SliceEditor: a modal 9-slice editor for image nodes.
--
-- Shows the image with the four SliceCenter edges as draggable guide lines,
-- numeric L/T/R/B fields, an editable source-image size (auto-detected via
-- EditableImage when Studio permits, editable fallback otherwise), and a live
-- preview of the sliced result stretched wide/tall so the edges are visible.
--
-- SliceEditor.open({
--   image = "rbxassetid://…",
--   rect = Rect,                 -- current SliceCenter
--   imageSize = Vector2?,        -- skip auto-detection when known
--   onCommit = function(Rect),   -- called once per finished gesture / field edit
-- })

local FigBlox = script:FindFirstAncestor("FigBlox")
local Create = require(FigBlox.UI.Create)
local Theme = require(FigBlox.UI.Theme)
local Widgets = require(FigBlox.UI.Widgets)
local Drag = require(FigBlox.UI.Drag)
local CursorHint = require(FigBlox.UI.CursorHint)
local Util = require(FigBlox.Core.Util)

local AssetService = game:GetService("AssetService")

local SliceEditor = {}

-- Best-effort native pixel size of the asset. EditableImage needs asset
-- permissions (and newer APIs take a Content), so every path is pcall-ed and
-- nil means "couldn't tell" — the modal's size fields cover that case.
local function detectImageSize(image: string): Vector2?
	local function try(fn): Vector2?
		local ok, editable = pcall(fn)
		if ok and editable then
			local ok2, size = pcall(function()
				return editable.Size
			end)
			pcall(function()
				editable:Destroy()
			end)
			if ok2 and typeof(size) == "Vector2" and size.X > 0 and size.Y > 0 then
				return size
			end
		end
		return nil
	end
	return try(function()
		return AssetService:CreateEditableImageAsync((Content :: any).fromUri(image))
	end) or try(function()
		return (AssetService :: any):CreateEditableImageAsync(image)
	end)
end

function SliceEditor.open(opts)
	opts = opts or {}
	local pal = Theme.palette()
	local fieldH = Theme.metrics.fieldH
	local image: string = opts.image or ""

	-- Local editing state; the document is only written through opts.onCommit.
	local rect: Rect = (typeof(opts.rect) == "Rect") and opts.rect or Rect.new(0, 0, 0, 0)
	local l, t, r, b = rect.Min.X, rect.Min.Y, rect.Max.X, rect.Max.Y
	local imgSize = opts.imageSize or detectImageSize(image)
		or Vector2.new(math.max(256, r * 2), math.max(256, b * 2))

	local refresh -- forward decl
	local function commit()
		if opts.onCommit then
			opts.onCommit(Rect.new(Util.round(l), Util.round(t), Util.round(r), Util.round(b)))
		end
	end
	local function clampAll()
		l = Util.clamp(l, 0, imgSize.X)
		r = Util.clamp(r, l, imgSize.X)
		t = Util.clamp(t, 0, imgSize.Y)
		b = Util.clamp(b, t, imgSize.Y)
	end

	Widgets.modal({
		title = "Slice editor",
		width = 372,
		height = 528,
		build = function(content)
			Create("UIListLayout", {
				FillDirection = Enum.FillDirection.Vertical,
				SortOrder = Enum.SortOrder.LayoutOrder,
				Padding = UDim.new(0, 8),
				Parent = content,
			})

			-- Stage: dark letterbox area holding the image + guides ------------
			local stage = Create("Frame", {
				BackgroundColor3 = pal.canvasBg,
				BorderSizePixel = 0,
				ClipsDescendants = true,
				Size = UDim2.new(1, 0, 0, 244),
				LayoutOrder = 1,
				Parent = content,
				Children = { Widgets.corner(6), Widgets.stroke(pal.border, 1) },
			})
			local img = Create("ImageLabel", {
				Image = image,
				ScaleType = Enum.ScaleType.Stretch, -- exact fill = linear px mapping
				BackgroundTransparency = 1,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				ZIndex = 602,
				Parent = stage,
			})
			-- Letterbox the display to the source aspect (re-run when size edited).
			local function layoutImage()
				local aw, ah = 344, 228 -- stage inner space (approx, minus stroke)
				local scale = math.min(aw / math.max(1, imgSize.X), ah / math.max(1, imgSize.Y))
				img.Size = UDim2.fromOffset(math.max(8, imgSize.X * scale), math.max(8, imgSize.Y * scale))
			end
			layoutImage()

			-- Guides: 1px line + a wide invisible grab strip each ---------------
			local fields = {} -- letter -> controller (set)
			local previewSlice
			local function makeGuide(vertical: boolean, getPos: () -> number, setPos: (number) -> ())
				local line = Create("Frame", {
					BackgroundColor3 = pal.accent,
					BorderSizePixel = 0,
					AnchorPoint = vertical and Vector2.new(0.5, 0) or Vector2.new(0, 0.5),
					Size = vertical and UDim2.new(0, 1, 1, 0) or UDim2.new(1, 0, 0, 1),
					ZIndex = 603,
					Parent = img,
				})
				local strip = Create("TextButton", {
					Text = "",
					AutoButtonColor = false,
					BackgroundTransparency = 1,
					AnchorPoint = vertical and Vector2.new(0.5, 0) or Vector2.new(0, 0.5),
					Size = vertical and UDim2.new(0, 11, 1, 0) or UDim2.new(1, 0, 0, 11),
					ZIndex = 604,
					Parent = img,
				})
				-- A small grip dot mid-line so the guide reads as draggable.
				Create("Frame", {
					BackgroundColor3 = pal.accent,
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(0.5, 0.5),
					Size = UDim2.fromOffset(7, 7),
					ZIndex = 605,
					Parent = strip,
					Children = { Widgets.corner(99), Widgets.stroke(Color3.new(1, 1, 1), 1) },
				})
				CursorHint.bind(strip, "resize", vertical and 0 or 90)
				local function place()
					local axisSize = vertical and imgSize.X or imgSize.Y
					local s = (axisSize > 0) and (getPos() / axisSize) or 0
					local pos = vertical and UDim2.fromScale(s, 0) or UDim2.fromScale(0, s)
					line.Position = pos
					strip.Position = pos
				end
				strip.InputBegan:Connect(function(input)
					if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
						return
					end
					local moved = false
					Drag.begin(input, function(pos)
						moved = true
						local ap, asz = img.AbsolutePosition, img.AbsoluteSize
						local px
						if vertical then
							px = (pos.X - ap.X) / math.max(1, asz.X) * imgSize.X
						else
							px = (pos.Y - ap.Y) / math.max(1, asz.Y) * imgSize.Y
						end
						setPos(px)
						clampAll()
						refresh()
					end, function()
						if moved then
							commit()
						end
					end)
				end)
				return place
			end
			local placers = {
				makeGuide(true, function() return l end, function(v) l = math.min(v, r) end),
				makeGuide(true, function() return r end, function(v) r = math.max(v, l) end),
				makeGuide(false, function() return t end, function(v) t = math.min(v, b) end),
				makeGuide(false, function() return b end, function(v) b = math.max(v, t) end),
			}

			-- Numeric fields ----------------------------------------------------
			-- Small prefixed px field; scrubbing edits live and commits on release.
			local function pxField(parent, letter, getV, setV)
				local frame = Create("Frame", {
					BackgroundColor3 = pal.inputBg,
					Size = UDim2.new(0.25, -3, 1, 0),
					Parent = parent,
					Children = { Widgets.corner(4), Widgets.stroke(pal.inputBorder, 1) },
				})
				Create("TextLabel", {
					Text = letter,
					BackgroundTransparency = 1,
					FontFace = Theme.font.regular,
					TextSize = 12,
					TextColor3 = pal.dimText,
					TextXAlignment = Enum.TextXAlignment.Left,
					Position = UDim2.fromOffset(6, 0),
					Size = UDim2.new(0, 12, 1, 0),
					ZIndex = 603,
					Parent = frame,
				})
				local box = Create("TextBox", {
					Text = Util.fmt(getV()),
					ClearTextOnFocus = false,
					FontFace = Theme.font.regular,
					TextSize = 13,
					TextColor3 = pal.text,
					TextXAlignment = Enum.TextXAlignment.Left,
					BackgroundTransparency = 1,
					Position = UDim2.fromOffset(19, 0),
					Size = UDim2.new(1, -23, 1, 0),
					ZIndex = 603,
					Parent = frame,
				})
				box.FocusLost:Connect(function()
					setV(Util.toNumber(box.Text, getV()))
					clampAll()
					refresh()
					commit()
				end)
				local hotspot = Create("TextButton", {
					Text = "",
					AutoButtonColor = false,
					BackgroundTransparency = 1,
					Size = UDim2.new(0, 18, 1, 0),
					ZIndex = 604,
					Parent = frame,
				})
				Widgets.bindScrub(hotspot, {
					value = getV,
					apply = function(v)
						setV(v)
						clampAll()
						refresh()
					end,
					onEnd = commit, -- one document write (undo entry) per scrub
					min = 0,
				})
				return {
					set = function(text)
						if not box:IsFocused() then
							box.Text = text
						end
					end,
				}
			end

			local edgeRow = Create("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, fieldH),
				LayoutOrder = 2,
				Parent = content,
				Children = { Widgets.hlist(4) },
			})
			fields.L = pxField(edgeRow, "L", function() return l end, function(v) l = v end)
			fields.T = pxField(edgeRow, "T", function() return t end, function(v) t = v end)
			fields.R = pxField(edgeRow, "R", function() return r end, function(v) r = v end)
			fields.B = pxField(edgeRow, "B", function() return b end, function(v) b = v end)

			-- Source image size (auto-detected when possible; editable fallback).
			local _, sizeControl = Widgets.row("Image px", { parent = content, labelWidth = 64, layoutOrder = 3 })
			local function sizeField(isX: boolean)
				local box = Widgets.textInput({
					text = Util.fmt(isX and imgSize.X or imgSize.Y),
					align = Enum.TextXAlignment.Center,
					size = UDim2.new(0.5, -2, 1, 0),
					parent = sizeControl,
					onCommit = function(text)
						local v = math.max(1, Util.toNumber(text, isX and imgSize.X or imgSize.Y))
						imgSize = isX and Vector2.new(v, imgSize.Y) or Vector2.new(imgSize.X, v)
						clampAll()
						layoutImage()
						refresh()
						commit()
					end,
				})
				return box
			end
			sizeField(true)
			sizeField(false)

			-- Result preview: the sliced image stretched wide so edges show.
			Create("TextLabel", {
				Text = "Preview",
				BackgroundTransparency = 1,
				FontFace = Theme.font.regular,
				TextSize = 11,
				TextColor3 = pal.subText,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 4,
				Parent = content,
			})
			local previewWrap = Create("Frame", {
				BackgroundColor3 = pal.canvasBg,
				BorderSizePixel = 0,
				Size = UDim2.new(1, 0, 0, 72),
				LayoutOrder = 5,
				Parent = content,
				Children = { Widgets.corner(6), Widgets.stroke(pal.border, 1), Widgets.padding(8) },
			})
			previewSlice = Create("ImageLabel", {
				Image = image,
				ScaleType = Enum.ScaleType.Slice,
				SliceCenter = Rect.new(l, t, r, b),
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				ZIndex = 603,
				Parent = previewWrap,
			})

			Widgets.button({
				text = "Done",
				primary = true,
				parent = content,
				layoutOrder = 6,
				size = UDim2.new(1, 0, 0, fieldH + 6),
				onClick = function()
					commit()
					Widgets.closePopups()
				end,
			})

			refresh = function()
				for _, place in ipairs(placers) do
					place()
				end
				fields.L.set(Util.fmt(Util.round(l)))
				fields.T.set(Util.fmt(Util.round(t)))
				fields.R.set(Util.fmt(Util.round(r)))
				fields.B.set(Util.fmt(Util.round(b)))
				previewSlice.SliceCenter = Rect.new(math.max(0, l), math.max(0, t), math.max(l, r), math.max(t, b))
			end
			refresh()
		end,
	})
end

return SliceEditor
