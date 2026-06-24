-- Util: small pure helpers shared across modules.

local Util = {}

local idCounter = 0
function Util.newId(prefix: string?): string
	idCounter += 1
	return (prefix or "n") .. "_" .. tostring(idCounter) .. "_" .. string.format("%x", math.random(0, 0xFFFFF))
end

-- Deep copy of plain tables. Roblox datatypes (UDim2, Color3, Vector2,
-- EnumItem, ...) are immutable userdata and are intentionally copied by
-- reference, which is correct and cheap.
function Util.deepCopy(value: any): any
	if typeof(value) == "table" then
		local out = {}
		for k, v in pairs(value) do
			out[k] = Util.deepCopy(v)
		end
		return out
	end
	return value
end

function Util.clamp(n: number, min: number, max: number): number
	if n < min then
		return min
	elseif n > max then
		return max
	end
	return n
end

function Util.round(n: number, decimals: number?): number
	local m = 10 ^ (decimals or 0)
	return math.floor(n * m + 0.5) / m
end

function Util.lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

-- Format a number for display in a field (trim trailing zeros).
function Util.fmt(n: number): string
	if n ~= n then
		return "0"
	end
	local r = Util.round(n, 3)
	if r == math.floor(r) then
		return tostring(math.floor(r))
	end
	return tostring(r)
end

function Util.toNumber(s: string, fallback: number): number
	local n = tonumber(s)
	if n == nil or n ~= n then
		return fallback
	end
	return n
end

-- Is a point (px,py) inside the rect at (rx,ry) with size (rw,rh)?
function Util.pointInRect(px: number, py: number, rx: number, ry: number, rw: number, rh: number): boolean
	return px >= rx and px <= rx + rw and py >= ry and py <= ry + rh
end

-- Relative luminance, used to pick readable text over a swatch.
function Util.luminance(color: Color3): number
	return 0.2126 * color.R + 0.7152 * color.G + 0.0722 * color.B
end

function Util.colorToHex(color: Color3): string
	return string.format("%02X%02X%02X",
		math.floor(color.R * 255 + 0.5),
		math.floor(color.G * 255 + 0.5),
		math.floor(color.B * 255 + 0.5))
end

function Util.hexToColor(hex: string): Color3?
	hex = hex:gsub("#", ""):gsub("%s", "")
	if #hex == 3 then
		hex = hex:sub(1, 1):rep(2) .. hex:sub(2, 2):rep(2) .. hex:sub(3, 3):rep(2)
	end
	if #hex ~= 6 then
		return nil
	end
	local r = tonumber(hex:sub(1, 2), 16)
	local g = tonumber(hex:sub(3, 4), 16)
	local b = tonumber(hex:sub(5, 6), 16)
	if not r or not g or not b then
		return nil
	end
	return Color3.fromRGB(r, g, b)
end

return Util
