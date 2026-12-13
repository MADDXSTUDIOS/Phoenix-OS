-- Add Program: install single-file programs from Pastebin or a web link into
-- /opt/<id>, where they show up in the Start menu like any other app.
-- Administrators only (/opt is read-only for everyone else).
--
--   local installer = require("installer")
--   local id, err = installer.install("n6T2tgzu", "Clock", { desktop = true })
--   installer.uninstall("clock")
--   for _, app in ipairs(installer.list()) do print(app.id, app.name, app.source) end
local I = {}

-- A plain window picture for installed programs that ask for a desktop icon.
local ICON = { { "\131\131\131\131", "bbbb", "0000" }, { "\143\143\143\143", "0000", "____" } }
local ICON_BIG = { { "\131\131\131\131\131\131", "bbbbbb", "000000" }, { "\128\128\128\128\128\128", "000000", "000000" }, { "\143\143\143\143\143\143", "000000", "______" } }

-- "n6T2tgzu" or "pastebin.com/n6T2tgzu" -> the raw Pastebin link; any other link stays as it is.
function I.resolve(source)
    source = (source or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if source == "" then return nil, "Give a Pastebin code or a link" end
    local code = source:match("^[%w]+$") or source:match("^https?://pastebin%.com/raw/([%w]+)$")
        or source:match("^https?://pastebin%.com/([%w]+)$") or source:match("^pastebin%.com/([%w]+)$")
    if code then return "https://pastebin.com/raw/" .. code, code end
    if not source:match("^https?://") then source = "https://" .. source end
    return source
end

-- A folder name from the program's name: "My Clock!" -> "my-clock"
function I.idFor(name)
    local id = name:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
    if id == "" then id = "program" end
    return id
end

-- Download the program and check it's Lua. Returns the code, or nil and why not.
function I.fetch(source)
    if not http then return nil, "The internet (http) is turned off on this server" end
    local url, err = I.resolve(source)
    if not url then return nil, err end
    local ok, res = pcall(http.get, url .. (url:find("?", 1, true) and "&" or "?") .. "cb=" .. os.epoch("utc"))
    if not ok or not res then return nil, "Couldn't download " .. url end
    local code = res.readAll() or ""
    res.close()
    if code == "" then return nil, "That link is empty" end
    local fn, perr = load(code, "=program", "t", {})
    if not fn then return nil, "That isn't a Lua program (" .. tostring(perr) .. ")" end
    return code, url
end

-- Install it. opts: { desktop = true, group = "Programs", replace = true }
function I.install(source, name, opts)
    opts = opts or {}
    local _, admin = phoenix.user()
    if not admin then return nil, "Only administrators can add programs" end
    if type(name) ~= "string" or not name:match("%S") then return nil, "Give the program a name" end
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    local id = I.idFor(name)
    local dir = "/opt/" .. id
    if fs.exists(dir) and not opts.replace then return nil, "A program called " .. id .. " is already installed", "exists" end
    local code, url = I.fetch(source)
    if not code then return nil, url end
    if fs.exists(dir) then fs.delete(dir) end
    fs.makeDir(dir)
    local f = fs.open(dir .. "/main.lua", "w")
    f.write(code)
    f.close()
    local cfg = { name = name, source = url, installed = os.epoch("utc"), w = 46, h = 15 }
    if opts.group then cfg.group = opts.group end
    if opts.desktop then cfg.icon, cfg.iconBig = ICON, ICON_BIG end
    f = fs.open(dir .. "/app.cfg", "w")
    f.write(textutils.serialize(cfg))
    f.close()
    phoenix.rescanApps()
    return id
end

function I.uninstall(id)
    local _, admin = phoenix.user()
    if not admin then return nil, "Only administrators can remove programs" end
    local dir = "/opt/" .. tostring(id)
    if type(id) ~= "string" or id:find("[/.]") or not fs.isDir(dir) then return nil, "No program called " .. tostring(id) end
    fs.delete(dir)
    phoenix.rescanApps()
    return true
end

-- Installed programs: { { id, name, source }, ... }
function I.list()
    local out = {}
    if not fs.isDir("/opt") then return out end
    for _, id in ipairs(fs.list("/opt")) do
        local cfg = "/opt/" .. id .. "/app.cfg"
        if fs.exists(cfg) then
            local f = fs.open(cfg, "r")
            local data = textutils.unserialize(f.readAll() or "") or {}
            f.close()
            out[#out + 1] = { id = id, name = data.name or id, source = data.source }
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

return I
