-- Phoenix OS file packing: makes Phoenix's own Lua files about half the size on disk.
--
-- Packed files start with "\27PHX1". Phoenix unpacks them whenever anything opens
-- them (see system/boot.lua), so Editor, Shell, require and loadfile all see the
-- normal text and nothing else needs to know. A file without the marker is read as
-- it is, so an unpacked copy (an edited system file, say) still works.
--
-- The format is plain LZ77 (repeats replaced by "copy N bytes from D back"):
--   byte t < 128:   a run of t + 1 bytes copied as they are
--   byte t >= 128:  a repeat of (t - 128) + 4 bytes, from the next two bytes' distance back
-- This file and system/boot.lua are never packed themselves: they're what unpacks.

local P = {}

P.MAGIC = "\27PHX1"
local MAGIC = P.MAGIC
local byte, char, sub, concat = string.byte, string.char, string.sub, table.concat
local MIN, MAX, WINDOW, TRIES = 4, 131, 65535, 32

function P.isPacked(s)
    return type(s) == "string" and sub(s, 1, #MAGIC) == MAGIC
end

-- Which installed files get packed: Phoenix's own Lua code, apart from what does the
-- unpacking (boot.lua and this file) and startup.lua.
function P.packable(path)
    path = tostring(path):gsub("^/+", "")
    if path == "system/boot.lua" or path == "lib/pack.lua" then return false end
    return path:match("%.lua$") ~= nil and (path:match("^system/") or path:match("^lib/") or path:match("^apps/")) ~= nil
end

-- Which files Phoenix unpacks when they're read: its own, plus Lua files of installed
-- apps (the Ember Store packs Phoenix Software's own apps; anything else is never
-- packed, and a file without the marker is read as it is).
function P.readable(path)
    path = tostring(path):gsub("^/+", "")
    return P.packable(path) or (path:match("^opt/[^/]+/.+%.lua$") ~= nil)
end

-- yield(): called now and then on long jobs so CC doesn't stop the program for
-- running too long without yielding.
function P.pack(s, yield)
    local n = #s
    if n < 64 then return s end -- not worth it
    local b = {}
    for i = 1, n do b[i] = byte(s, i) end
    local head, prev = {}, {}
    local out, lit = { MAGIC }, nil
    local function flushLit(upto)
        -- literals from lit to upto, in runs of at most 128
        while lit and lit <= upto do
            local e = math.min(upto, lit + 127)
            out[#out + 1] = char(e - lit) .. sub(s, lit, e)
            lit = e + 1
        end
        lit = nil
    end
    local function insert(i)
        if i + 2 > n then return end
        local key = b[i] * 65536 + b[i + 1] * 256 + b[i + 2]
        prev[i] = head[key]
        head[key] = i
    end
    local i, steps = 1, 0
    while i <= n do
        local bestLen, bestDist = 0, 0
        if i + MIN - 1 <= n then
            local key = b[i] * 65536 + b[i + 1] * 256 + b[i + 2]
            local cand, tries = head[key], TRIES
            local limit = math.min(MAX, n - i + 1)
            while cand and tries > 0 and i - cand <= WINDOW do
                if b[cand + bestLen] == b[i + bestLen] then
                    local l = 0
                    while l < limit and b[cand + l] == b[i + l] do l = l + 1 end
                    if l > bestLen then
                        bestLen, bestDist = l, i - cand
                        if l == limit then break end
                    end
                end
                cand = prev[cand]
                tries = tries - 1
            end
        end
        if bestLen >= MIN then
            if lit then flushLit(i - 1) end
            out[#out + 1] = char(128 + bestLen - MIN, math.floor(bestDist / 256), bestDist % 256)
            for k = i, i + bestLen - 1 do insert(k) end
            i = i + bestLen
        else
            lit = lit or i
            insert(i)
            i = i + 1
        end
        steps = steps + 1
        if yield and steps % 20000 == 0 then yield() end
    end
    if lit then flushLit(n) end
    local packed = concat(out)
    if #packed >= n then return s end -- didn't help: keep it as it is
    return packed
end

-- Packed text back to the original. Anything without the marker comes back unchanged.
function P.unpack(s)
    if not P.isPacked(s) then return s end
    local o, on = {}, 0
    local i, n = #MAGIC + 1, #s
    -- (damaged data stops with an error rather than reading past the end, copying
    -- from before the start, or growing without limit)
    local LIMIT = 4 * 1024 * 1024
    while i <= n do
        local t = byte(s, i)
        if t < 128 then
            if i + t + 1 > n then error("packed file is damaged", 0) end
            for k = i + 1, i + t + 1 do on = on + 1; o[on] = byte(s, k) end
            i = i + t + 2
        else
            if i + 2 > n then error("packed file is damaged", 0) end
            local len = t - 128 + MIN
            local dist = byte(s, i + 1) * 256 + byte(s, i + 2)
            local from = on - dist
            if dist == 0 or from < 0 then error("packed file is damaged", 0) end
            for k = from + 1, from + len do on = on + 1; o[on] = o[k] end
            i = i + 3
        end
        if on > LIMIT then error("packed file is damaged", 0) end
    end
    local parts = {}
    for k = 1, on, 4096 do parts[#parts + 1] = char(table.unpack(o, k, math.min(on, k + 4095))) end
    return concat(parts)
end

return P
