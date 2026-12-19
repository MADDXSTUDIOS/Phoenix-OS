-- Prints a file packed with Phoenix's packer.  lua5.2 packfile.lua <pack.lua> <file>
local packer, path = ...
local P = dofile(packer)
io.write(P.pack(io.open(path, "rb"):read("*a")))
