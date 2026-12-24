-- Phoenix OS wallpapers: pictures drawn by code, so they fit any screen size.
--
-- Each wallpaper is a function giving the colour (a CC hex digit) of one pixel.
-- The screen has 2x3 pixels per character (CC's block characters), and each
-- character can only show two colours, so the picture is squeezed into that at
-- the end. Only the 16 system colours exist: changing the palette for a
-- wallpaper would change every program's colours too.
local sys = sys
local WP = {}

------------------------------------------------------------------ helpers
local floor, sin, cos, sqrt, abs, max, min = math.floor, math.sin, math.cos, math.sqrt, math.abs, math.max, math.min

local BAYER = { { 0, 8, 2, 10 }, { 12, 4, 14, 6 }, { 3, 11, 1, 9 }, { 15, 7, 13, 5 } }
-- Ordered dithering: true for a share t (0..1) of pixels, spread evenly.
local function dither(x, y, t) return t * 16 > BAYER[y % 4 + 1][x % 4 + 1] + 0.5 end

-- A colour from a list of colours spread evenly over t = 0..1, dithered between them.
local function ramp(stops, t, x, y)
    local n = #stops - 1
    t = max(0, min(0.9999, t)) * n
    local i = floor(t)
    return dither(x, y, t - i) and stops[i + 2] or stops[i + 1]
end

-- A steady pseudo-random number 0..1 for a pixel (the same every time it's drawn).
local function hash(x, y, seed)
    local n = sin(x * 12.9898 + y * 78.233 + (seed or 0) * 37.719) * 43758.5453
    return n - floor(n)
end

-- Rolling hills: the height (0..1 of the screen, from the top) of a ridge at x.
local function ridge(x, w, base, a1, f1, a2, f2, phase)
    local u = x / w * 6.283
    return base + a1 * sin(u * f1 + phase) + a2 * sin(u * f2 + phase * 2.3)
end

------------------------------------------------------------------ the pictures
-- Each takes (x, y, w, h) in pixels and returns a hex colour digit.
local pictures = {}

-- Sunset: purple sky into orange, a striped sun, hills in front.
pictures.sunset = function(x, y, w, h)
    local horizon = h * 0.72
    local back = ridge(x, w, 0.66, 0.04, 1.3, 0.02, 3.1, 0.4) * h
    local front = ridge(x, w, 0.80, 0.05, 0.9, 0.025, 2.7, 2.0) * h
    if y >= front then return "f" end
    if y >= back then return "a" end
    local sx, sy, r = w * 0.5, horizon * 0.86, min(w, h) * 0.30
    local dx, dy = x - sx, y - sy
    if dx * dx + dy * dy <= r * r then
        local t = (y - (sy - r)) / (2 * r)
        -- gaps widening down through the lower half of the sun
        if t > 0.5 and floor(y) % 4 < (t - 0.45) * 6 then return "1" end
        return t < 0.55 and "4" or "1"
    end
    return ramp({ "a", "2", "2", "6", "1" }, y / horizon, x, y)
end

-- Night: stars, a crescent moon, and a city skyline with lit windows.
pictures.night = function(x, y, w, h)
    -- buildings: each block of 6-10 pixels gets its own height
    local bx = floor(x / 7)
    local height = h * (0.12 + 0.22 * hash(bx, 7, 3))
    if y > h - height then
        local wx, wy = x % 7, floor(y) % 3
        if wx >= 1 and wx <= 5 and wy == 1 and hash(x, floor(y / 3), 9) < 0.18 then return "4" end
        return "7"
    end
    local mx, my, r = w * 0.8, h * 0.22, min(w, h) * 0.11
    local d1 = (x - mx) ^ 2 + (y - my) ^ 2
    local d2 = (x - mx - r * 0.45) ^ 2 + (y - my + r * 0.2) ^ 2
    if d1 <= r * r and d2 > (r * 0.85) ^ 2 then return "0" end
    local s = hash(x, y, 1)
    if s < 0.008 then return "0" end
    if s < 0.016 then return "8" end
    return ramp({ "f", "f", "f", "f", "b" }, y / h, x, y)
end

-- Hills: blue sky, white clouds, green hills. A nod to a certain famous wallpaper.
pictures.hills = function(x, y, w, h)
    local back = ridge(x, w, 0.62, 0.06, 0.7, 0.02, 2.3, 1.1) * h
    local front = ridge(x, w, 0.78, 0.07, 1.1, 0.02, 3.3, 0.2) * h
    if y >= front then return ramp({ "5", "d" }, (y - front) / (h - front + 1) * 1.4, x, y) end
    if y >= back then return ramp({ "d", "5" }, (y - back) / (front - back + 1), x, y) end
    -- clouds: a few soft blobs made of circles
    local clouds = { { 0.2, 0.2, 0.09 }, { 0.27, 0.17, 0.07 }, { 0.33, 0.21, 0.06 }, { 0.68, 0.12, 0.06 }, { 0.74, 0.1, 0.08 }, { 0.8, 0.13, 0.05 } }
    for _, c in ipairs(clouds) do
        local dx, dy = (x - c[1] * w), (y - c[2] * h) * 1.6
        local r = c[3] * w
        if dx * dx + dy * dy <= r * r then return dither(x, y, 0.85) and "0" or "3" end
    end
    return ramp({ "b", "b", "3" }, y / back, x, y)
end

-- Aurora: green and blue ribbons over dark mountains.
pictures.aurora = function(x, y, w, h)
    local mount = ridge(x, w, 0.82, 0.08, 1.7, 0.04, 4.1, 0.9) * h
    if y >= mount then
        -- snow on the peaks
        if y < mount + 2 and mount < h * 0.8 then return "8" end
        return "7"
    end
    local u = x / w
    local centre = h * (0.34 + 0.10 * sin(u * 7.1) + 0.05 * sin(u * 17.3 + 1))
    local d = (y - centre) / (h * 0.12)
    local glow = 1 - abs(d)
    if d < 0 then glow = 1 + d * 0.5 end -- the ribbons fade upward, sharp at the bottom
    if glow > 0 then
        return ramp({ "f", "b", "9", "d", "5" }, glow * (0.75 + 0.25 * sin(u * 31)), x, y)
    end
    local s = hash(x, y, 4)
    if s < 0.006 then return "0" end
    return "f"
end

-- Retro: a striped sun over a glowing grid, eighties style.
pictures.retro = function(x, y, w, h)
    local horizon = h * 0.6
    if y >= horizon then
        local depth = (y - horizon) / (h - horizon) -- 0 at the horizon, 1 at the bottom
        -- horizontal lines get further apart towards you
        local z = 1 / (depth + 0.08)
        if (z % 2.2) < 0.4 * (depth + 0.3) + 0.25 then return "2" end
        -- lines running into the distance, meeting in the middle
        local spread = (x - w / 2) / (depth + 0.05)
        if abs(spread % (w * 0.3)) < 2.5 + depth * 4 then return "2" end
        return depth < 0.1 and "a" or "f"
    end
    local sx, sy, r = w * 0.5, horizon - h * 0.02, min(w, h) * 0.34
    local dx, dy = x - sx, y - sy
    if dx * dx + dy * dy <= r * r then
        local t = (y - (sy - r)) / (2 * r)
        if t > 0.45 and floor(y) % 4 < (t - 0.4) * 7 then return "a" end
        return t < 0.4 and "4" or (t < 0.7 and "1" or "2")
    end
    local s = hash(x, y, 7)
    if s < 0.006 and y < horizon * 0.6 then return "0" end
    return ramp({ "f", "f", "a", "a", "2" }, y / horizon, x, y)
end

-- Waves: layered sea in blues, with foam on each crest.
pictures.waves = function(x, y, w, h)
    local layers = { { 0.30, "3" }, { 0.45, "9" }, { 0.60, "b" }, { 0.76, "b" }, { 0.90, "7" } }
    local colour = nil
    for i, l in ipairs(layers) do
        local top = h * (l[1] + 0.035 * sin(x / w * 6.283 * (1.5 + i * 0.6) + i * 1.7))
        if y >= top then
            colour = (y < top + 1.5 and i > 1) and "0" or l[2]
            if i >= 4 then colour = (y < top + 1.5) and "3" or (i == 5 and "7" or "b") end
        end
    end
    if colour then return colour end
    -- sky with a pale sun
    local dx, dy = x - w * 0.78, y - h * 0.16
    if dx * dx + dy * dy <= (min(w, h) * 0.08) ^ 2 then return "0" end
    return ramp({ "3", "0" }, y / (h * 0.3), x, y)
end

-- Phoenix: rising flames on black.
pictures.flame = function(x, y, w, h)
    local u = x / w
    -- flame height varies along the bottom, like tongues of fire
    local tongues = 0.45 + 0.18 * sin(u * 23 + 0.7) * sin(u * 7.3) + 0.08 * sin(u * 51)
    local t = (h - y) / h / tongues -- 0 at the bottom, 1 at a flame's tip
    if t < 1 then
        return ramp({ "0", "4", "1", "e", "e", "f" }, t + 0.08 * sin(y * 0.9 + u * 40), x, y)
    end
    -- embers drifting up
    if hash(x, y, 11) < 0.006 then return hash(x, y, 12) < 0.5 and "1" or "4" end
    return "f"
end


-- Phoenix OS logo: an orange tile with a white flame, beside the name, on blue
-- with two thin swooshes. Clean and flat, no dithering.
local EMBLEM = {
    "..111111111111..",
    ".11111111111111.",
    "1111111011111111",
    "1111111001111111",
    "1111110001111111",
    "1111110000111111",
    "1111100000101111",
    "1111100000001111",
    "1111000000000111",
    "1111000010000111",
    "1111000111000111",
    "1111100111001111",
    "1111110111011111",
    "1111111000111111",
    ".11111111111111.",
    "..111111111111..",
}

-- A tiny 4x5 pixel font, just the letters the name needs.
local FONT = {
    P = { "1110", "1001", "1110", "1000", "1000" }, H = { "1001", "1001", "1111", "1001", "1001" },
    O = { "0110", "1001", "1001", "1001", "0110" }, E = { "1111", "1000", "1110", "1000", "1111" },
    N = { "1001", "1101", "1011", "1001", "1001" }, I = { "1110", "0100", "0100", "0100", "1110" },
    X = { "1001", "1001", "0110", "1001", "1001" }, S = { "0111", "1000", "0110", "0001", "1110" },
    M = { "1001", "1111", "1001", "1001", "1001" }, A = { "0110", "1001", "1111", "1001", "1001" },
    R = { "1110", "1001", "1110", "1010", "1001" },
    [" "] = { "0000", "0000", "0000", "0000", "0000" },
}
local NAME = "PHOENIX OS"

pictures.logo = function(x, y, w, h)
    local es = max(1, floor(min(w * 0.22, h * 0.34) / 16)) -- size of one emblem pixel
    local ts = es -- letter pixel size
    local ew, textW, textH = 16 * es, #NAME * 5 * ts - ts, 5 * ts
    local gap = 5 * es
    -- keep clear of the desktop icons down the left: two columns of them on a standard screen
    local reserve = w < 150 and 44 or floor(w * 0.12)
    local room = w - reserve
    local stacked = ew + gap + textW > room * 0.92 -- not enough room side by side: name goes under
    local left, top, tx, ty
    if stacked then
        left = reserve + floor((room - ew) / 2)
        top = floor(h * 0.40 - (ew + 3 * ts + textH) / 2)
        tx, ty = reserve + floor((room - textW) / 2), top + ew + 3 * ts
    else
        left = reserve + floor((room - (ew + gap + textW)) / 2)
        top = floor(h * 0.42 - ew / 2)
        tx, ty = left + ew + gap, top + floor((ew - textH) / 2)
    end
    -- the emblem
    local ex, ey = floor((x - left) / es), floor((y - top) / es)
    if ex >= 0 and ex < 16 and ey >= 0 and ey < 16 then
        local c = EMBLEM[ey + 1]:sub(ex + 1, ex + 1)
        if c ~= "." then return c end
    end
    -- the name, beside it (or under it): PHOENIX in white, OS in orange
    if y >= ty and y < ty + textH and x >= tx and x < tx + textW then
        local col = floor((x - tx) / ts)
        local n = floor(col / 5) + 1
        local glyph = FONT[NAME:sub(n, n)]
        local gx, gy = col % 5, floor((y - ty) / ts)
        if glyph and gx < 4 and glyph[gy + 1]:sub(gx + 1, gx + 1) == "1" then return n > 8 and "1" or "0" end
    end
    -- two thin swooshes across the lower part
    local u = x / w
    local c1 = h * (0.80 - 0.10 * sin(u * 2.6 + 0.4))
    local c2 = h * (0.86 - 0.08 * sin(u * 2.2 + 0.9))
    if abs(y - c1) < 0.8 then return "3" end
    if abs(y - c2) < 0.8 then return "9" end
    return "b"
end

-- The sign-in screen: the Phoenix OS wallpaper with the logo moved to the bottom,
-- under the swooshes, leaving the middle clear for the user tiles. Not offered as a
-- desktop wallpaper. Small screens get a mini emblem so it fits.
local MINI_EMBLEM = { ".11111111.", "1111001111", "1110000111", "1100000011", "1100110011", ".11111111." }
pictures.signin = function(x, y, w, h)
    local mini = h < 90
    local es = 1
    local emblem = mini and MINI_EMBLEM or EMBLEM
    local ew, eh = #emblem[1] * es, #emblem * es
    local ts = 1
    local textW, textH = #NAME * 5 * ts - ts, 5 * ts
    local gap = mini and 3 or 4
    -- line everything up with the character cells (2 pixels wide, 3 tall) so the
    -- small lettering isn't smeared across two characters
    local left = floor((w - (ew + gap + textW)) / 4) * 2
    local top = floor((h - eh - (mini and 5 or 8)) / 3) * 3
    local tx, ty = left + ew + gap, top + floor((eh - textH) / 2)
    tx = tx + tx % 2
    -- the emblem or a letter at this pixel, if any
    local function logo(px, py)
        local ex, ey = floor((px - left) / es), floor((py - top) / es)
        if ex >= 0 and ex < #emblem[1] and ey >= 0 and ey < #emblem then
            local c = emblem[ey + 1]:sub(ex + 1, ex + 1)
            if c ~= "." then return c end
        end
        if py >= ty and py < ty + textH and px >= tx and px < tx + textW then
            local col = floor((px - tx) / ts)
            local n = floor(col / 5) + 1
            local glyph = FONT[NAME:sub(n, n)]
            local gx, gy = col % 5, floor((py - ty) / ts)
            if glyph and gx < 4 and glyph[gy + 1]:sub(gx + 1, gx + 1) == "1" then return n > 8 and "1" or "0" end
        end
    end
    local c = logo(x, y)
    if c then return c end
    local u = x / w
    local c1 = top - h * (0.10 - 0.05 * sin(u * 2.6 + 0.4))
    local c2 = top - h * (0.05 - 0.04 * sin(u * 2.2 + 0.9))
    local swoosh = (abs(y - c1) < 0.8 and "3") or (abs(y - c2) < 0.8 and "9") or nil
    if not swoosh then return "b" end
    -- The logo sits on top of the swooshes. A character can only show two colours, so
    -- where a swoosh runs through a character that has part of the logo in it, the
    -- swoosh steps behind (that bit is left blue) rather than knock a letter out.
    local cx, cy = x - x % 2, y - y % 3
    for py = cy, cy + 2 do
        for px = cx, cx + 1 do
            if logo(px, py) then return "b" end
        end
    end
    return swoosh
end

-- Phoenix Manor: corporate variant of the Phoenix OS wallpaper. Same layout,
-- dark red palette: black background, red tile with a white capital P,
-- PHOENIX in white, MANOR in red, red/orange swooshes.
local MANOR_EMBLEM = {
    "..eeeeeeeeeeee..",
    ".eeeeeeeeeeeeee.",
    "eeeeeeeeeeeeeeee",
    "eeee0000000eeeee",
    "eeee00000000eeee",
    "eeee00eeee00eeee",
    "eeee00eeee00eeee",
    "eeee00000000eeee",
    "eeee0000000eeeee",
    "eeee00eeeeeeeeee",
    "eeee00eeeeeeeeee",
    "eeee00eeeeeeeeee",
    "eeee00eeeeeeeeee",
    "eeeeeeeeeeeeeeee",
    ".eeeeeeeeeeeeee.",
    "..eeeeeeeeeeee..",
}
-- small screens' sign-in gets a mini tile so the logo fits at the bottom
local MANOR_MINI = { ".eeeeeeee.", "ee00000eee", "ee00ee00ee", "ee00000eee", "ee00eeeeee", ".eeeeeeee." }
-- M needs five columns: in four it reads as an H
local MANOR_GLYPH = { M = { "10001", "11011", "10101", "10001", "10001" } }
local function glyphOf(ch) return MANOR_GLYPH[ch] or FONT[ch] end

-- width of a word in pixels at text size ts (one blank column between letters)
local function wordW(word, ts)
    local n = 0
    for i = 1, #word do n = n + #glyphOf(word:sub(i, i))[1] + 1 end
    return (n - 1) * ts
end

-- the colour of the word at (tx, ty) at this pixel, if any
local function manorWord(x, y, tx, ty, ts, word, colour)
    if y < ty or y >= ty + 5 * ts or x < tx then return end
    local col, gy = floor((x - tx) / ts), floor((y - ty) / ts)
    for i = 1, #word do
        local g = glyphOf(word:sub(i, i))
        local gw = #g[1]
        if col < gw then
            if g[gy + 1]:sub(col + 1, col + 1) == "1" then return colour end
            return
        end
        col = col - gw - 1
        if col < 0 then return end
    end
end

-- "PHOENIX MANOR" on one line from (tx, ty): PHOENIX white, MANOR red
local function manorName(x, y, tx, ty, ts)
    return manorWord(x, y, tx, ty, ts, "PHOENIX", "0")
        or manorWord(x, y, tx + wordW("PHOENIX ", ts) + ts, ty, ts, "MANOR", "e")
end
local function nameW(ts) return wordW("PHOENIX ", ts) + ts + wordW("MANOR", ts) end

pictures.manor = function(x, y, w, h)
    local es = max(1, floor(min(w * 0.22, h * 0.34) / 16))
    local ts = es
    local ew, textW, textH = 16 * es, nameW(ts), 5 * ts
    local gap = 5 * es
    local reserve = w < 150 and 44 or floor(w * 0.12)
    local room = w - reserve
    local stacked = ew + gap + textW > room * 0.92
    -- "PHOENIX MANOR" is wider than the space beside the desktop icons on a
    -- standard screen, so there the name goes on two lines
    local twoLines = stacked and textW > room * 0.92
    local nameH = twoLines and (textH * 2 + 2 * ts) or textH
    local left, top, tx, ty
    if stacked then
        left = reserve + floor((room - ew) / 2)
        top = floor(h * 0.40 - (ew + 3 * ts + nameH) / 2)
        tx, ty = reserve + floor((room - textW) / 2), top + ew + 3 * ts
    else
        left = reserve + floor((room - (ew + gap + textW)) / 2)
        top = floor(h * 0.42 - ew / 2)
        tx, ty = left + ew + gap, top + floor((ew - textH) / 2)
    end
    local ex, ey = floor((x - left) / es), floor((y - top) / es)
    if ex >= 0 and ex < 16 and ey >= 0 and ey < 16 then
        local c = MANOR_EMBLEM[ey + 1]:sub(ex + 1, ex + 1)
        if c ~= "." then return c end
    end
    local tc
    if twoLines then
        local w1, w2 = wordW("PHOENIX", ts), wordW("MANOR", ts)
        tc = manorWord(x, y, reserve + floor((room - w1) / 2), ty, ts, "PHOENIX", "0")
            or manorWord(x, y, reserve + floor((room - w2) / 2), ty + textH + 2 * ts, ts, "MANOR", "e")
    else
        tc = manorName(x, y, tx, ty, ts)
    end
    if tc then return tc end
    local u = x / w
    local c1 = h * (0.80 - 0.10 * sin(u * 2.6 + 0.4))
    local c2 = h * (0.86 - 0.08 * sin(u * 2.2 + 0.9))
    if abs(y - c1) < 0.8 then return "e" end
    if abs(y - c2) < 0.8 then return "1" end
    return "f"
end

-- Phoenix Manor sign-in: same idea as pictures.signin, dark red palette,
-- logo at the bottom under the swooshes, middle clear for the sign-in box.
pictures.manor_signin = function(x, y, w, h)
    local mini = h < 90
    local emblem = mini and MANOR_MINI or MANOR_EMBLEM
    local ew, eh = #emblem[1], #emblem
    local textW, textH = nameW(1), 5
    local gap = mini and 3 or 4
    -- line up with the character cells (2 pixels wide, 3 tall) so the small
    -- lettering isn't smeared across two characters
    local left = floor((w - (ew + gap + textW)) / 4) * 2
    local top = floor((h - eh - (mini and 5 or 8)) / 3) * 3
    local tx, ty = left + ew + gap, top + floor((eh - textH) / 2)
    tx = tx + tx % 2
    local function logo(px, py)
        local ex, ey = px - left, py - top
        if ex >= 0 and ex < ew and ey >= 0 and ey < eh then
            local c = emblem[ey + 1]:sub(ex + 1, ex + 1)
            if c ~= "." then return c end
        end
        return manorName(px, py, tx, ty, 1)
    end
    local c = logo(x, y)
    if c then return c end
    local u = x / w
    -- on small screens the swooshes sit a little higher so they don't crowd the name
    local lift = mini and 0.06 or 0
    local c1 = top - h * (0.10 + lift - 0.05 * sin(u * 2.6 + 0.4))
    local c2 = top - h * (0.05 + lift - 0.04 * sin(u * 2.2 + 0.9))
    local swoosh = (abs(y - c1) < 0.8 and "e") or (abs(y - c2) < 0.8 and "1") or nil
    if not swoosh then return "f" end
    -- where a swoosh runs through a character holding part of the logo, the
    -- swoosh steps behind rather than knock a letter out
    local cx, cy = x - x % 2, y - y % 3
    for py = cy, cy + 2 do
        for px = cx, cx + 1 do
            if logo(px, py) then return "f" end
        end
    end
    return swoosh
end

WP.list = {
    { id = "solid", name = "Solid colour" },
    { id = "logo", name = "Phoenix OS" },
    { id = "manor", name = "Phoenix Manor" },
    { id = "sunset", name = "Sunset" },
    { id = "night", name = "Night City" },
    { id = "hills", name = "Hills" },
    { id = "aurora", name = "Aurora" },
    { id = "retro", name = "Retro" },
    { id = "waves", name = "Waves" },
    { id = "flame", name = "Flames" },
}

------------------------------------------------------------------ squeezing into characters
-- RGB of each colour digit, for picking the nearer of two colours.
local rgb = {}
local function loadPalette()
    for i = 0, 15 do
        local c = sys.theme.palette[2 ^ i] or 0
        rgb[("%x"):format(i)] = { floor(c / 65536) % 256, floor(c / 256) % 256, c % 256 }
    end
end
local function dist(a, b)
    local p, q = rgb[a], rgb[b]
    return (p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2 + (p[3] - q[3]) ^ 2
end

-- Draw a wallpaper for a W x H character screen.
-- Returns rows { { text, fg, bg }, ... } and base[y][x] = the main colour of each character.
local cache = {}
function WP.render(id, W, H)
    local key = id .. ":" .. W .. "x" .. H
    if cache[key] then return cache[key].rows, cache[key].base end
    local pic = pictures[id]
    if not pic then return nil end
    loadPalette()
    local pw, ph = W * 2, H * 3
    local rows, base = {}, {}
    local px = {}
    for cy = 1, H do
        local t, f, b, bs = {}, {}, {}, {}
        for cx = 1, W do
            local counts, order = {}, {}
            for i = 0, 5 do
                local x, y = (cx - 1) * 2 + i % 2, (cy - 1) * 3 + floor(i / 2)
                local c = pic(x, y, pw, ph)
                px[i] = c
                if not counts[c] then counts[c] = 0; order[#order + 1] = c end
                counts[c] = counts[c] + 1
            end
            table.sort(order, function(p, q) return counts[p] > counts[q] end)
            local main, other = order[1], order[2] or order[1]
            -- each pixel becomes whichever of the two colours is nearer
            for i = 0, 5 do
                local c = px[i]
                if c ~= main and c ~= other then px[i] = dist(c, main) <= dist(c, other) and main or other end
            end
            local bgc = px[5] -- CC always shows the bottom-right pixel in the background colour
            local fgc = bgc == main and other or main
            local code = 128
            for i = 0, 4 do
                if px[i] ~= bgc then code = code + 2 ^ i end
            end
            t[cx], f[cx], b[cx], bs[cx] = string.char(code), fgc, bgc, main
        end
        rows[cy] = { table.concat(t), table.concat(f), table.concat(b) }
        base[cy] = bs
    end
    -- keep the sign-in screen's picture and the desktop's; drop anything older
    local keep = {}
    for k, v in pairs(cache) do if k:match("^signin:") then keep[k] = v end end
    keep[key] = { rows = rows, base = base }
    cache = keep
    return rows, base
end

return WP
