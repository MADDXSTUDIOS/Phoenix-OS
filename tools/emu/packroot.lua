-- Slims and packs an emulated computer's Phoenix files the way install.lua does.
--   lua5.2 tools/emu/packroot.lua <repo> <computer root>
local repo, root = ...
local P = dofile(repo .. "/lib/pack.lua")
local src = io.open(repo .. "/lib/update.lua"):read("*a")
local U = {}
load("local U = ... " .. src:match("(function U%.slim%(src%).-\nend)\n"))(U)
for path in io.lines() do
    if path:match("%.lua$") then
        local f = io.open(root .. "/" .. path, "rb")
        if f then
            local s = U.slim(f:read("*a")); f:close()
            if P.packable(path) then
                local p = P.pack(s)
                assert(P.unpack(p) == s, "pack didn't round-trip: " .. path)
                s = p
            end
            f = assert(io.open(root .. "/" .. path, "wb")); f:write(s); f:close()
        end
    end
end
