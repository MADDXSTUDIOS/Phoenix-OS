-- Add Program: install single-file programs from Pastebin or a web link into
-- /opt/<id>, where they show up in the Start menu like any other app.
-- Administrators only (/opt is read-only for everyone else).
--
--   local installer = require("installer")
--   local id, err = installer.install("n6T2tgzu", "Clock", { desktop = true })
--   installer.uninstall("clock")
--   for _, app in ipairs(installer.list()) do print(app.id, app.name, app.source) end
local I = {}

-- Administrator rights for an install or removal: a standard user's program asks an
-- admin to sign it off (User Account Control).
local function needAdmin(what)
    if phoenix.isAdmin and phoenix.isAdmin() then return true end
    if phoenix.elevate and phoenix.elevate(what) then return true end
    local _, admin = phoenix.user()
    return admin
end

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
    -- a program already on this computer (picked with Browse in Add Program)
    if type(source) == "string" and source:sub(1, 1) == "/" then
        if not fs.exists(source) or fs.isDir(source) then return nil, "Can't find " .. source end
        local f = fs.open(source, "r")
        local code = f.readAll() or ""
        f.close()
        if code == "" then return nil, "That file is empty" end
        local fn, perr = load(code, "=program", "t", {})
        if not fn then return nil, "That isn't a Lua program (" .. tostring(perr) .. ")" end
        return code, source
    end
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

------------------------------------------------------------------ floppy disks
local function goodIdOk(id) return type(id) == "string" and id ~= "" and id:match("^[%w_%-]+$") ~= nil end
-- Floppy disks in drives that a program can go on: { side, path, id, label, free }.
function I.floppies()
    local out = {}
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "drive" and disk.hasData(side) then
            local path = disk.getMountPath(side)
            if path and not fs.isReadOnly(path) then
                out[#out + 1] = { side = side, path = "/" .. path, id = disk.getID(side), label = disk.getLabel(side),
                    free = fs.getFreeSpace(path) }
            end
        end
    end
    return out
end

-- The floppy (from I.floppies()) an installed app lives on, if it's in a drive:
-- returns floppy, or nil + why. Apps on this computer return false.
function I.floppyOf(id)
    local f = goodIdOk(id) and fs.open("/opt/" .. id .. "/app.cfg", "r")
    if not f then return false end
    local cfg = textutils.unserialize(f.readAll() or "") or {}
    f.close()
    if type(cfg.floppy) ~= "table" then return false end
    for _, d in ipairs(I.floppies()) do
        if d.id == cfg.floppy.id then return d end
    end
    return nil, "Put the floppy disk " .. (cfg.floppy.label and ('"' .. cfg.floppy.label .. '" ') or "") .. "in a disk drive first"
end

-- Where an app's files go: /opt/<id>, or its folder on a floppy disk.
local function homeFor(id, floppy)
    if floppy then return floppy.path .. "/phoenix-apps/" .. id end
    return "/opt/" .. id
end
I.homeFor = homeFor

-- The install box: this computer or a floppy disk, and whether it goes on the
-- desktop. Returns { floppy = <one of I.floppies()> or nil, desktop = bool }, or nil
-- for Cancel. opts.desktop: what the tick starts as.
function I.ask(t, name, opts)
    opts = opts or {}
    local ui = require("ui")
    local disks = I.floppies()
    local lines = { "Put it on:", "", "", "", "" }
    local form, x, y, w, h = ui.box(t, "Install " .. name, lines, 1, 42)
    local onFloppy = false
    local choice = { desktop = opts.desktop == true }
    local here, there, note
    local function mark()
        here.bg, here.fg = onFloppy and colors.lightGray or colors.blue, onFloppy and colors.black or colors.white
        if there then there.bg, there.fg = onFloppy and colors.blue or colors.lightGray, onFloppy and colors.white or colors.black end
    end
    here = form:add(ui.button({ x = x + 2, y = y + 3, text = "This computer", onClick = function() onFloppy = false mark() end }))
    if #disks > 0 then
        local d = disks[1]
        local label = "Floppy " .. (d.label or tostring(d.id))
        there = form:add(ui.button({ x = x + 18, y = y + 3, text = ui.fit(label, w - 21), onClick = function() onFloppy = true mark() end }))
        note = form:add(ui.label({ x = x + 2, y = y + 4, w = w - 4, text = math.floor(d.free / 1024) .. " KB free on the floppy",
            fg = colors.gray, bg = colors.white }))
    else
        note = form:add(ui.label({ x = x + 2, y = y + 4, w = w - 4, text = "(No floppy disk in a drive)", fg = colors.gray, bg = colors.white }))
    end
    form:add(ui.checkbox({ x = x + 2, y = y + 5, text = "Add to desktop", value = choice.desktop, bg = colors.white,
        onChange = function(_, v) choice.desktop = v end }))
    form:add(ui.button({ x = x + w - 21, y = y + h - 2, w = 11, text = "Install", bg = colors.blue, fg = colors.white,
        onClick = function() form.result = true form.done = true end }))
    form:add(ui.button({ x = x + w - 9, y = y + h - 2, w = 8, text = "Cancel", onClick = function() form.result = false form.done = true end }))
    mark()
    if not ui.run(form) then return nil end
    choice.floppy = onFloppy and disks[1] or nil
    return choice
end

-- Install it. opts: { desktop = true, group = "Programs", replace = true, floppy = <from I.floppies()> }
function I.install(source, name, opts)
    opts = opts or {}
    if not needAdmin("add " .. tostring(name)) then return nil, "Only administrators can add programs" end
    if type(name) ~= "string" or not name:match("%S") then return nil, "Give the program a name" end
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    local id = I.idFor(name)
    local dir = "/opt/" .. id
    if fs.exists(dir) and not opts.replace then return nil, "A program called " .. id .. " is already installed", "exists" end
    local code, url = I.fetch(source)
    if not code then return nil, url end
    local home = homeFor(id, opts.floppy)
    if opts.floppy and #code > (fs.getFreeSpace(opts.floppy.path) - 1024) then return nil, "Not enough space on the floppy disk" end
    if fs.exists(dir) then fs.delete(dir) end
    fs.makeDir(dir)
    if home ~= dir then
        if fs.exists(home) then fs.delete(home) end
        fs.makeDir(home)
    end
    local f = fs.open(home .. "/main.lua", "w")
    f.write(code)
    f.close()
    local cfg = { name = name, source = url, installed = os.epoch("utc"), w = 53, h = 21 }
    if opts.group then cfg.group = opts.group end
    -- its icon: one from the built-in set, or a letter tile from its name
    local icons = require("icons")
    local small, big = icons.get(opts.icon or "")
    if not small then small, big = icons.letter(name) end
    cfg.icon, cfg.iconBig = small, big
    cfg.desktop = opts.desktop == true
    if type(opts.args) == "string" and opts.args:match("%S") then cfg.args = opts.args:gsub("^%s+", ""):gsub("%s+$", "") end
    if opts.floppy then cfg.floppy = { id = opts.floppy.id, label = opts.floppy.label } end
    f = fs.open(dir .. "/app.cfg", "w")
    f.write(textutils.serialize(cfg))
    f.close()
    phoenix.rescanApps()
    return id
end

-- An app's id names its folder in /opt: letters, digits and dashes only (so it
-- can never point anywhere else, like "../../system").
local function goodId(id)
    return type(id) == "string" and id ~= "" and id:match("^[%w_%-]+$") ~= nil
end

function I.uninstall(id)
    if not goodId(id) or not fs.isDir("/opt/" .. id) then return nil, "No program called " .. tostring(id) end
    if not needAdmin("remove " .. tostring(id)) then return nil, "Only administrators can remove programs" end
    local dir = "/opt/" .. id
    local onDisk = I.floppyOf(id)
    if onDisk then
        local there = homeFor(id, onDisk)
        if fs.exists(there) then fs.delete(there) end
    end
    fs.delete(dir)
    phoenix.rescanApps()
    return true
end

-- Installed programs: { { id, name, source }, ... }
-- Give an installed program a different icon: an id from the built-in set, or
-- "letter" for its letter tile.
function I.setIcon(id, iconId)
    if not goodId(id) then return nil, "No program called " .. tostring(id) end
    if not needAdmin("change the icon of " .. tostring(id)) then return nil, "Only administrators can change program icons" end
    local path = "/opt/" .. tostring(id) .. "/app.cfg"
    local f = fs.open(path, "r")
    if not f then return nil, "No program called " .. tostring(id) end
    local cfg = textutils.unserialize(f.readAll() or "") or {}
    f.close()
    local icons = require("icons")
    local small, big = icons.get(iconId)
    if not small then small, big = icons.letter(cfg.name or id) end
    cfg.icon, cfg.iconBig = small, big
    f = fs.open(path, "w")
    f.write(textutils.serialize(cfg))
    f.close()
    phoenix.rescanApps()
    return true
end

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

------------------------------------------------------------------ Ember Store
-- The store's app list lives in its own repo, MADDXSTUDIOS/EmberStorePhoenixOS.
-- A development build following the dev branch reads the list (and Phoenix
-- Software's own app files) from that repo's dev branch too, so new apps and
-- layout changes can be tested before they reach everyone. If the dev list
-- can't be loaded, the main list is used instead and catalogue() says so, so
-- the Store can warn about it. Release builds always read main.
local STORE_BASE = "https://raw.githubusercontent.com/MADDXSTUDIOS/EmberStorePhoenixOS/"

local function storeBranch()
    if not (phoenix and phoenix.dev) then return "main" end
    local ok, update = pcall(require, "update")
    local branch = ok and update.getBranch and update.getBranch() or "main"
    return branch == "dev" and "dev" or "main"
end

local function get(url, binary)
    if not http then return nil, "The internet (http) is turned off on this server" end
    url = url .. (url:find("?", 1, true) and "&" or "?") .. "cb=" .. os.epoch("utc")
    local ok, res = pcall(http.get, { url = url, binary = binary })
    if not ok or not res then return nil, "Couldn't download " .. url:gsub("%?.*", "") end
    local body = res.readAll() or ""
    res.close()
    return body
end

-- The list of apps in the store, or nil and why not.
local function parseCatalogue(body)
    local list = textutils.unserialize(body:gsub("^%-%-[^\n]*", ""):gsub("\n%-%-[^\n]*", "\n"))
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, app in ipairs(list) do
        if type(app) == "table" and type(app.id) == "string" and app.id:match("^[%w%-]+$") and type(app.files) == "table" then
            out[#out + 1] = app
        end
    end
    return #out > 0 and out or nil
end

-- The last list that loaded, kept in the user's home folder: if the store's list is
-- ever broken or can't be reached, the store shows that one instead of nothing.
local function cachePath(branch)
    return "/usr/" .. phoenix.user() .. "/.storecache" .. (branch == "dev" and "-dev" or "")
end

-- Returns the list of apps, or nil and an error. A third result, true, means it's the
-- saved copy (the live one was broken or unreachable).
-- GitHub's raw file server keeps a copy for up to 5 minutes, whatever's added to the
-- address, so a fresh change to the list can look missing. Asking GitHub which commit
-- is newest, then reading the list from that exact commit, always gets the real one.
-- (If GitHub's API can't be reached, or its hourly limit is used up, the normal
-- address is used instead.)
local function latestList(branch)
    local ok, res = pcall(http.get, "https://api.github.com/repos/MADDXSTUDIOS/EmberStorePhoenixOS/commits/" .. branch)
    if ok and res then
        local sha = (res.readAll() or ""):match('"sha"%s*:%s*"(%x+)"')
        res.close()
        if sha then
            local body = get(STORE_BASE .. sha .. "/apps.cfg")
            if body then return body end
        end
    end
    return get(STORE_BASE .. branch .. "/apps.cfg")
end

-- On the dev list, Phoenix Software's own app files come from the dev branch
-- as well (the list's links point at main): a new app that only exists on dev
-- can then be installed, and layout changes are what actually gets tested.
-- Other people's apps keep the links their listing gives.
local function devFiles(list)
    for _, app in ipairs(list) do
        for name, url in pairs(app.files) do
            if type(url) == "string" then app.files[name] = url:gsub("^(https://raw%.githubusercontent%.com/MADDXSTUDIOS/EmberStorePhoenixOS/)main/", "%1dev/") end
        end
        if type(app.versionUrl) == "string" then
            app.versionUrl = app.versionUrl:gsub("^(https://raw%.githubusercontent%.com/MADDXSTUDIOS/EmberStorePhoenixOS/)main/", "%1dev/")
        end
    end
    return list
end

local function loadList(branch)
    local body, err
    if http then body, err = latestList(branch) else body, err = get(STORE_BASE .. branch .. "/apps.cfg") end
    local list = body and parseCatalogue(body)
    if list then
        local f = fs.open(cachePath(branch), "w")
        if f then f.write(body) f.close() end
        return branch == "dev" and devFiles(list) or list
    end
    return nil, err, body ~= nil
end

-- Returns the list, or nil and an error. A third result, true, means it's the
-- saved copy. A fourth, true, means this is a dev build that had to fall back
-- to the main list (the dev one couldn't be loaded).
function I.catalogue()
    local branch = storeBranch()
    local list, err, broken = loadList(branch)
    if list then return list end
    if branch == "dev" then
        local main = loadList("main")
        if main then return main, nil, nil, true end
    end
    local f = fs.open(cachePath(branch), "r")
    if f then
        local saved = parseCatalogue(f.readAll() or "")
        f.close()
        if saved then return branch == "dev" and devFiles(saved) or saved, nil, true end
    end
    if not broken then return nil, err end
    return nil, "The store's app list is broken. Try again in a few minutes."
end

-- The newest version of a store app: from its versionUrl if it has one.
function I.latest(app)
    if app.versionUrl then
        local body = get(app.versionUrl)
        local v = body and body:match("^%s*v?([%w%.%-]+)")
        if v then return v end
    end
    return app.version
end

-- What's installed from the store: { [id] = { version =, name = } }
function I.installedFromStore()
    local out = {}
    for _, app in ipairs(I.list()) do
        local f = fs.open("/opt/" .. app.id .. "/app.cfg", "r")
        local cfg = f and textutils.unserialize(f.readAll() or "") or {}
        if f then f.close() end
        if cfg.store then out[cfg.store] = { version = cfg.version, name = cfg.name, id = app.id } end
    end
    return out
end

-- "3.10.0" is newer than "3.9.2"
function I.newer(a, b)
    local pa, pb = {}, {}
    for n in tostring(a):gmatch("%d+") do pa[#pa + 1] = tonumber(n) end
    for n in tostring(b):gmatch("%d+") do pb[#pb + 1] = tonumber(n) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

-- Install (or update) a store app. Everything is downloaded and checked before
-- anything is written, so a failed download leaves the old version working.
-- progress(done, total, file) is called as files arrive.
function I.installApp(app, progress, opts)
    opts = opts or {}
    if type(app) ~= "table" or not goodId(app.id) then return nil, "That isn't a program in the Ember Store" end
    for name in pairs(type(app.files) == "table" and app.files or {}) do
        -- each file lands in the app's own folder: plain names (or sub/folders), nothing climbing out
        if type(name) ~= "string" or name == "" or name:sub(1, 1) == "/" or name:find("\\", 1, true) then return nil, "Bad file name in " .. app.id end
        for part in name:gmatch("[^/]+") do
            if part == "." or part == ".." then return nil, "Bad file name in " .. app.id end
        end
    end
    if not needAdmin("install " .. tostring(app.name)) then return nil, "Only administrators can install apps" end
    local names = {}
    for name in pairs(app.files) do
        if type(name) ~= "string" or name:find("%.%.") or name:sub(1, 1) == "/" then return nil, "Bad file name in the store listing" end
        names[#names + 1] = name
    end
    table.sort(names)
    if not app.files["main.lua"] then return nil, "The store listing has no main.lua" end
    local got = {}
    for i, name in ipairs(names) do
        if progress then progress(i - 1, #names, name) end
        local body, err = get(app.files[name], true)
        if not body or body == "" then return nil, err or ("Couldn't download " .. name) end
        got[name] = body
    end
    if not load(got["main.lua"], "=" .. app.name, "t", {}) then return nil, "The download isn't a working Lua program" end
    -- room for it? (files it replaces give their space back)
    local need, freed = 0, 0
    for _, name in ipairs(names) do
        need = need + #got[name]
    end
    -- Phoenix Software's apps are packed as they're written: count what they'll really take
    if app.badge == "official" and type(app.installed) == "number" and app.installed > 0 and app.installed < need then
        need = app.installed
    end
    for _, name in ipairs(names) do
        local old = homeFor(app.id, opts.floppy) .. "/" .. name
        if fs.exists(old) then freed = freed + fs.getSize(old) end
    end
    local free = fs.getFreeSpace(opts.floppy and opts.floppy.path or "/") + freed
    if need > free - 2048 then
        return nil, ("Not enough space: %s needs %d KB, and there's only %d KB free. Settings > Storage shows what's using it.")
            :format(app.name, math.ceil(need / 1024), math.floor(free / 1024))
    end
    local version = I.latest(app) or "?"
    local dir = homeFor(app.id, opts.floppy)
    if opts.floppy and not fs.exists("/opt/" .. app.id) then fs.makeDir("/opt/" .. app.id) end
    -- keep the user's own files in the app's folder (anything the store didn't put there)
    if fs.exists(dir) then
        for _, name in ipairs(names) do
            if fs.exists(dir .. "/" .. name) then fs.delete(dir .. "/" .. name) end
        end
    else
        fs.makeDir(dir)
    end
    -- Phoenix Software's own apps are slimmed and packed like Phoenix itself (a third
    -- of the size). Each packed file is read back first: if this Phoenix can't unpack
    -- it (an older one), the normal file is written instead.
    local packer
    -- (not on a floppy: Phoenix only unpacks files on its own disk)
    if app.badge == "official" and not opts.floppy then
        local okP, P = pcall(dofile, "/lib/pack.lua")
        local okU, U = pcall(require, "update")
        if okP and type(P) == "table" and P.readable and okU and type(U) == "table" and U.slim then packer = { P = P, slim = U.slim } end
    end
    local function breathe()
        os.queueEvent("store_breathe")
        os.pullEvent("store_breathe")
    end
    for i, name in ipairs(names) do
        local body = got[name]
        local plain
        if packer and name:match("%.lua$") then
            if progress then progress(i - 1, #names, "Packing " .. name) end
            local okS, slim = pcall(packer.slim, body)
            if okS and type(slim) == "string" then
                plain = slim
                local okK, packed = pcall(packer.P.pack, slim, breathe)
                if okK and type(packed) == "string" and packer.P.unpack(packed) == slim then body = packed else body = slim end
            end
        end
        local path = dir .. "/" .. name
        local f = fs.open(path, "wb")
        f.write(body)
        f.close()
        if plain and body ~= plain then
            local r = fs.open(path, "rb")
            local back = r and r.readAll()
            if r then r.close() end
            if back ~= plain then
                f = fs.open(path, "wb")
                f.write(plain)
                f.close()
            end
        end
    end
    local cfg = {
        name = app.name, store = app.id, version = version, author = app.author,
        icon = app.icon, iconBig = app.iconBig, w = app.w or 46, h = app.h or 15,
        maximised = app.maximised, minW = app.minW, minH = app.minH,
        group = type(app.group) == "string" and app.group or nil,
        short = type(app.short) == "string" and app.short or nil,
        style = app.style == "bare" and "bare" or nil,
        -- a Shell tool: run by typing its command in Shell, not from the Start menu
        tool = app.kind == "tool" or nil,
        command = app.kind == "tool" and type(app.command) == "string" and app.command:match("^[%w_%-]+$") and app.command or nil,
        usage = app.kind == "tool" and type(app.usage) == "table" and app.usage or nil,
        summary = app.kind == "tool" and app.summary or nil,
        desktop = nil, -- set below: false when "Add to desktop" was unticked
        floppy = opts.floppy and { id = opts.floppy.id, label = opts.floppy.label } or nil,
    }
    -- (written out, not "x and false or nil": that's always nil in Lua)
    if opts.desktop == false then cfg.desktop = false end
    -- an update keeps the desktop choice made when it was installed
    if opts.desktop == nil then
        local of = fs.open("/opt/" .. app.id .. "/app.cfg", "r")
        local old = of and textutils.unserialize(of.readAll() or "")
        if of then of.close() end
        if type(old) == "table" and old.desktop == false then cfg.desktop = false end
    end
    -- the app's entry always lives on this computer (so it's in the Start menu even
    -- with the floppy out); a floppy keeps a copy too
    local f = fs.open("/opt/" .. app.id .. "/app.cfg", "w")
    f.write(textutils.serialize(cfg))
    f.close()
    if opts.floppy then
        f = fs.open(dir .. "/app.cfg", "w")
        if f then f.write(textutils.serialize(cfg)) f.close() end
    end
    if progress then progress(#names, #names) end
    phoenix.rescanApps()
    return app.id, version
end

return I
