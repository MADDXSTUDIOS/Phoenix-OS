-- Prints a file slimmed the way the installer does it.  lua5.2 slim.lua <repo> <file>
local repo, path = ...
local src = io.open(repo .. "/lib/update.lua"):read("*a")
local U = {}
load("local U = ... " .. src:match("(function U%.slim%(src%).-\nend)\n"))(U)
io.write(U.slim(io.open(path, "rb"):read("*a")))
