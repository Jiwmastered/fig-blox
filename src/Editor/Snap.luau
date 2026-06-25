-- Snap: Figma-style alignment snapping. Works in widget-space absolute pixels.
--
-- Candidate "snap lines" come from the parent and sibling rects: each contributes
-- its left/center/right (vertical lines) and top/center/bottom (horizontal lines).
-- The moving rect's own 3 lines per axis are tested against them; the closest
-- within `threshold` wins per axis. Returns the position deltas plus guide
-- segments to draw where the alignment occurred.

local Snap = {}

Snap.THRESHOLD = 7 -- screen pixels

-- Vertical snap lines (constant X) with the y-extent of their source rect.
local function collectX(refs)
	local out = {}
	for _, r in ipairs(refs) do
		local lo, hi = r.y, r.y + r.h
		table.insert(out, { pos = r.x, lo = lo, hi = hi })
		table.insert(out, { pos = r.x + r.w / 2, lo = lo, hi = hi })
		table.insert(out, { pos = r.x + r.w, lo = lo, hi = hi })
	end
	return out
end

-- Horizontal snap lines (constant Y) with the x-extent of their source rect.
local function collectY(refs)
	local out = {}
	for _, r in ipairs(refs) do
		local lo, hi = r.x, r.x + r.w
		table.insert(out, { pos = r.y, lo = lo, hi = hi })
		table.insert(out, { pos = r.y + r.h / 2, lo = lo, hi = hi })
		table.insert(out, { pos = r.y + r.h, lo = lo, hi = hi })
	end
	return out
end

-- Best snap of any of `movingLines` to any candidate, within threshold.
-- Returns delta (to add to the rect), the matched candidate, and the snapped pos.
local function best(movingLines, cands, threshold)
	local bestDelta, bestCand, bestPos
	for _, ml in ipairs(movingLines) do
		for _, c in ipairs(cands) do
			local d = c.pos - ml
			if math.abs(d) <= threshold and (not bestDelta or math.abs(d) < math.abs(bestDelta)) then
				bestDelta, bestCand, bestPos = d, c, c.pos
			end
		end
	end
	return bestDelta, bestCand, bestPos
end

-- rect = {x,y,w,h} (top-left + size, abs px). refs = array of same.
-- Returns dx, dy (to translate rect by) and guides = { {x1,y1,x2,y2}, ... }.
function Snap.move(rect, refs, threshold)
	threshold = threshold or Snap.THRESHOLD
	local mx = { rect.x, rect.x + rect.w / 2, rect.x + rect.w }
	local my = { rect.y, rect.y + rect.h / 2, rect.y + rect.h }

	local dx, candX, posX = best(mx, collectX(refs), threshold)
	local dy, candY, posY = best(my, collectY(refs), threshold)
	dx = dx or 0
	dy = dy or 0

	local guides = {}
	local sx, sy = rect.x + dx, rect.y + dy
	if candX then
		local lo = math.min(sy, candX.lo)
		local hi = math.max(sy + rect.h, candX.hi)
		table.insert(guides, { posX, lo, posX, hi })
	end
	if candY then
		local lo = math.min(sx, candY.lo)
		local hi = math.max(sx + rect.w, candY.hi)
		table.insert(guides, { lo, posY, hi, posY })
	end
	return dx, dy, guides
end

-- Snap a single edge value to the nearest candidate line on an axis.
-- axis = "x" or "y". Returns snappedValue (or original) and a guide or nil.
function Snap.edge(value, refs, axis, otherLo, otherHi, threshold)
	threshold = threshold or Snap.THRESHOLD
	local cands = axis == "x" and collectX(refs) or collectY(refs)
	local bestD, bestC
	for _, c in ipairs(cands) do
		local d = c.pos - value
		if math.abs(d) <= threshold and (not bestD or math.abs(d) < math.abs(bestD)) then
			bestD, bestC = d, c
		end
	end
	if not bestC then
		return value, nil
	end
	local lo = math.min(otherLo, bestC.lo)
	local hi = math.max(otherHi, bestC.hi)
	local guide
	if axis == "x" then
		guide = { bestC.pos, lo, bestC.pos, hi }
	else
		guide = { lo, bestC.pos, hi, bestC.pos }
	end
	return bestC.pos, guide
end

return Snap
