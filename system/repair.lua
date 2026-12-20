-- Phoenix OS repair, for recovery mode (type `repair` in CraftOS): downloads the
-- installer from GitHub and runs it, which puts every Phoenix OS file back.
-- Accounts, settings and your files (/etc, /usr) are kept.
local REPO = "https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/"

if not http then
    printError("The http API is switched off, so Phoenix OS can't be downloaded.")
    return
end

-- the branch this computer updates from (main unless set otherwise)
local branch = "main"
if fs.exists("/etc/update.cfg") then
    local f = fs.open("/etc/update.cfg", "r")
    local cfg = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(cfg) == "table" and type(cfg.branch) == "string" and cfg.branch:match("^[%w._/-]+$")
        and not cfg.branch:find("..", 1, true) and cfg.branch:sub(1, 1) ~= "/" then branch = cfg.branch end
end

print("Getting the Phoenix OS installer (" .. branch .. ")...")
local res, err = http.get(REPO .. branch .. "/install.lua")
if not res then
    printError("Couldn't reach GitHub: " .. tostring(err))
    return
end
local code = res.readAll()
res.close()
local fn, lerr = load(code, "=install.lua", "t", _ENV)
if not fn then
    printError("The installer didn't load: " .. tostring(lerr))
    return
end
fn(branch)
