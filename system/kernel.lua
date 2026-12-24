-- Phoenix OS kernel: processes, the scheduler, the per-program sandbox and file permissions.
--
-- Phoenix runs on top of CraftOS but takes it over. The shared CraftOS tables
-- (fs, os, term, debug) are patched in place so every program, including the
-- ROM's own code, goes through the kernel's checks. Each program then gets its
-- own copy of the globals, so it can't change anything another program sees.
local sys = sys
local K = { procs = {}, apps = {}, appOrder = {}, timers = {}, session = nil, pending = nil, current = nil }

-- Locals for everything used on security paths, so nothing can be swapped out from under us.
local type, error, pairs, ipairs, tostring, select, setmetatable, pcall = type, error, pairs, ipairs, tostring, select, setmetatable, pcall
local cyield, ccreate, cresume, cstatus = coroutine.yield, coroutine.create, coroutine.resume, coroutine.status
local tpack, tunpack, tsort = table.pack, table.unpack, table.sort
local realG, realfs, realos, realterm, realdebug = _G, fs, os, term, debug
local native = sys.native
local combine, epoch = fs.combine, os.epoch
local orig = { fs = {}, os = {}, term = {}, debug = {} }
local nextPid = 1
local LOG = "/etc/events.log"

------------------------------------------------------------------ permissions
-- Path rules for this first version (rwx-style permissions come later):
--   administrators: everything
--   standard users: read /rom /apps /opt /lib; read and write their own /usr/<name>, /tmp and floppies
-- The app (an /opt/<id> folder) process p is running, if it's running one.
local function appOf(p)
    if p.appHome then return p.appHome end
    local prog = p.shellCtl and p.shellCtl.running and p.shellCtl.running()
    local id = type(prog) == "string" and combine(prog, ""):match("^opt/([^/]+)/")
    return id and ("/opt/" .. id) or nil
end
K.appOf = appOf

-- Apps (anything installed in /opt: Ember Store apps and Add Program programs)
-- only see what they need, even when an administrator runs them: their own
-- folder, the person's own files, /tmp, floppies, CraftOS's /rom, and Phoenix's
-- libraries and built-in apps (read only). Accounts (/etc), the system, other apps, other people's files and Phoenix's own hidden folders in
-- your home (.config, .trash, the Store's cache, other apps' .appdata) stay out
-- of sight. Apps' own hidden folders (like Sticky Notes' .notes) are fine.
local PRIVATE = { [".config"] = true, [".trash"] = true, [".storecache"] = true, [".storecache-dev"] = true }
local function appCan(p, home, path, write)
    if path == "" then return not write end
    local top, rest = path:match("^([^/]+)/?(.*)$")
    if top == "tmp" or top:match("^disk%d*$") then return true end
    -- /apps too: Open Shell here runs Phoenix's Shell inside an app's view
    if top == "rom" or top == "lib" or top == "apps" then return not write end
    if top == "opt" then
        if rest == "" then return not write end
        local id = home:match("([^/]+)$")
        return rest == id or rest:sub(1, #id + 1) == id .. "/"
    end
    if top == "usr" then
        if rest == "" then return not write end
        local user, sub = rest:match("^([^/]+)/?(.*)$")
        if user ~= p.user then return false end
        local first = sub:match("^([^/]+)")
        if first and PRIVATE[first:lower()] then return false end
        if first and first:lower() == ".appdata" then
            -- its own saves, which Phoenix keeps in .appdata/<id>
            local id = home:match("([^/]+)$")
            local rest2 = sub:sub(#".appdata/" + 1)
            if sub == ".appdata" then return not write end
            return rest2 == id or rest2:sub(1, #id + 1) == id .. "/"
        end
        return true
    end
    return false
end

local function can(p, path, write)
    if not p or p.system then return true end
    if type(path) ~= "string" then return true end -- let the real function raise the type error
    local home = appOf(p)
    if home then return appCan(p, home, combine(path, ""), write) end
    if p.admin then return true end
    path = combine(path, "")
    if path == "" then return not write end
    local top, rest = path:match("^([^/]+)/?(.*)$")
    if top == "tmp" then return true end
    if top == "rom" or top == "apps" or top == "opt" or top == "lib" then return not write end
    if top == "usr" then
        if rest == "" then return not write end
        return rest:match("^([^/]+)") == p.user
    end
    if top:match("^disk%d*$") then return true end
    return false
end
K.can = can

local function denied(path) return "/" .. combine(path, "") .. ": Access denied" end

------------------------------------------------------------------ boot guard
-- The files that decide how this computer starts. Standard users can't touch them
-- at all; an administrator's programs have to ask first (Allow / Block), so a
-- script can't quietly take over the next boot. Phoenix's own updater is trusted.
local function protected(path)
    if type(path) ~= "string" then return false end
    path = combine(path, ""):lower()
    if path == "" then return true end -- the whole disk
    if path == "startup.lua" or path == ".settings" then return true end
    local top = path:match("^([^/]+)")
    return top == "startup" or top == "system" or top == "lib" or top == "apps"
end
K.protected = protected

-- Phoenix's own files (the system, libraries, built-in apps and start-up) are locked
-- for everyone, administrators too, so nothing changes them by accident. An
-- administrator can open them up until the next restart (see the help pages on the
-- website); even then, the Allow / Block box still asks first.
local function core(path)
    path = combine(path, ""):lower()
    return path ~= ".settings" and protected(path)
end
K.coreOpen = false

-- Folders Phoenix can't do without: installed apps (/opt), accounts and settings
-- (/etc) and everyone's files (/usr). Their contents can change; the folders
-- themselves can't be deleted or moved, by anyone (Wipe runs as the system).
local ESSENTIAL = { opt = true, etc = true, usr = true }
local function essential(p, path)
    if p and p.system then return false end
    return ESSENTIAL[combine(path, ""):lower()] == true
end
local function keepOut(path) return "/" .. combine(path, "") .. ": Phoenix OS needs this folder" end

-- Accounts and settings (/etc) and installed apps (/opt): Phoenix's own apps change
-- them all the time (Settings, the Store, Add Program, the Shell's install), but
-- anything else an administrator runs has to ask first, like the start-up files.
local function dataFolder(path)
    if type(path) ~= "string" then return false end
    local top = combine(path, ""):lower():match("^([^/]+)")
    return top == "etc" or top == "opt"
end

-- Is process p one of Phoenix's own programs (and not a script run inside its Shell)?
local function phoenixOwn(p)
    if p.system then return true end
    local function ours(path)
        path = combine(tostring(path or ""), "")
        return path:sub(1, 5) == "apps/" or path:sub(1, 7) == "system/"
    end
    if not ours(p.path) or appOf(p) then return false end
    local prog = p.shellCtl and p.shellCtl.running and p.shellCtl.running()
    if type(prog) == "string" and combine(prog, "") ~= combine(p.path or "", "") and not ours(prog) then return false end
    return true
end
K.phoenixOwn = phoenixOwn

-- May process p write to path? Asks the person when it has to.
local function guardWrite(p, path)
    if p and not p.system and not p.sysTrust and dataFolder(path) and not phoenixOwn(p) then
        local d = p.sysDecision
        if d and d.run == K.runId(p) then return d.ok end
        return K.askSystemWrite(p, path)
    end
    if not p or p.system or p.sysTrust or not protected(path) then return true end
    if core(path) and not K.coreOpen then return false end
    local d = p.sysDecision
    if d and d.run == K.runId(p) then return d.ok end
    return K.askSystemWrite(p, path)
end

-- Which program run inside process p is going on (Shell runs programs in its own process).
function K.runId(p)
    local ctl = p.shellCtl
    return ctl and ctl.runId and ctl.runId() or 0
end

local function blocked(path)
    if core(path) and not K.coreOpen then return "/" .. combine(path, "") .. ": Phoenix OS files are locked" end
    return "/" .. combine(path, "") .. ": Blocked by Phoenix Security"
end

-- Run kernel code with full rights, whichever process happens to be calling.
local function privileged(fn, ...)
    local saved = K.current
    K.current = nil
    local r = tpack(pcall(fn, ...))
    K.current = saved
    if not r[1] then error(r[2], 0) end
    return tunpack(r, 2, r.n)
end
K.privileged = privileged

------------------------------------------------------------------ event log
function K.log(level, message)
    privileged(function()
        local line = os.date("%Y-%m-%d %H:%M:%S") .. " [" .. level .. "] " .. message .. "\n"
        if orig.fs.exists(LOG) and orig.fs.getSize(LOG) > 16384 then
            -- Keep the newest half so the log can't fill the disk.
            local f = orig.fs.open(LOG, "r")
            local data = f.readAll() or ""
            f.close()
            data = data:sub(#data - 8192)
            data = data:sub((data:find("\n", 1, true) or 0) + 1)
            f = orig.fs.open(LOG, "w")
            f.write(data)
            f.close()
        end
        local f = orig.fs.open(LOG, "a")
        if f then f.write(line) f.close() end
    end)
end

------------------------------------------------------------------ patching the shared APIs
local function patchFs()
    local o = orig.fs
    for k, v in pairs(realfs) do o[k] = v end
    local function guard(name, write)
        realfs[name] = function(path, ...)
            if not can(K.current, path, write) then error(denied(path), 2) end
            if write and not guardWrite(K.current, path) then error(blocked(path), 2) end
            return o[name](path, ...)
        end
    end
    -- Ember Store apps were mostly written for a plain CraftOS computer, where they
    -- treat the top of the drive as their own: data files at the top ("models/wall"),
    -- saves and settings at the top ("/worlds"), libraries dropped into /lib. In
    -- Phoenix each app (anything run from /opt/<app>) gets its own private top of the
    -- drive, in layers. For a path at the top of the drive (or in the app's own folder):
    --   1. the person's own copy for this app, /usr/<user>/.appdata/<app>/: anything
    --      the app has saved. Every write goes here, so standard users can save, each
    --      person has their own saves, and a Store update can't wipe them;
    --   2. the app's own folder, /opt/<app>/: the files it came with;
    --   3. the real drive.
    -- Never redirected: CraftOS's /rom, people's real files in /usr, /tmp, floppies and
    -- other apps' folders in /opt. Writing to "/startup.lua" this way only ever reaches
    -- the app's own copy, so it can't take over the computer either.
    local PASS = { rom = true, usr = true, tmp = true, opt = true }
    local homeOf = appOf
    -- For a process running an app: the path relative to the app's own top of the
    -- drive, its two layers, and the real path; nil when it isn't redirected.
    local function layers(path)
        local p = K.current
        local appHome = p and type(path) == "string" and homeOf(p)
        if not appHome then return nil end
        local abs, home = combine(path, ""), combine(appHome, "")
        local rel
        if abs == home or abs:sub(1, #home + 1) == home .. "/" then
            rel = abs:sub(#home + 2)
        else
            local top = abs:match("^([^/]+)")
            if not top or PASS[top] or top:match("^disk%d*$") then return nil end
            rel = abs
        end
        local mine = combine("usr/" .. p.user .. "/.appdata/" .. home:match("([^/]+)$"), rel)
        return rel, mine, combine(home, rel), abs
    end
    local function mine(path, write)
        local rel, own, shipped, real = layers(path)
        if not rel then return path end
        if write then
            local dir = fs.getDir(own)
            if dir ~= "" and not o.exists(dir) then o.makeDir(dir) end
            -- appending to a file it came with: start from that file
            if write == "a" and not o.exists(own) then
                local from = o.exists(shipped) and shipped or (o.exists(real) and real)
                if from and not o.isDir(from) then o.copy(from, own) end
            end
            return own
        end
        if o.exists(own) then return own end
        if o.exists(shipped) then return shipped end
        return real
    end
    local function guardRead(name)
        realfs[name] = function(path, ...)
            path = mine(path)
            if not can(K.current, path, false) then error(denied(path), 2) end
            return o[name](path, ...)
        end
    end
    for _, n in ipairs({ "getSize", "attributes" }) do guardRead(n) end
    for _, n in ipairs({ "getDrive", "getFreeSpace", "getCapacity" }) do guard(n, false) end
    for _, n in ipairs({ "makeDir", "delete" }) do
        realfs[n] = function(path, ...)
            path = mine(path, true)
            if not can(K.current, path, true) then error(denied(path), 2) end
            if n == "delete" and essential(K.current, path) then error(keepOut(path), 2) end
            if not guardWrite(K.current, path) then error(blocked(path), 2) end
            K.fsChanged = true
            return o[n](path, ...)
        end
    end
    realfs.exists = function(path) path = mine(path) return can(K.current, path, false) and o.exists(path) end
    realfs.isDir = function(path) path = mine(path) return can(K.current, path, false) and o.isDir(path) end
    realfs.isReadOnly = function(path)
        if not can(K.current, path, true) then return true end
        return o.isReadOnly(path)
    end
    realfs.list = function(path)
        local rel, own, shipped, real = layers(path)
        if rel then
            -- everything the app can see there, from all three layers
            local seen, out = {}, {}
            for _, dir in ipairs({ own, shipped, real }) do
                if o.isDir(dir) and can(K.current, dir, false) then
                    for _, name in ipairs(o.list(dir)) do
                        if not seen[name] then seen[name] = true out[#out + 1] = name end
                    end
                end
            end
            if #out == 0 and not o.isDir(own) and not o.isDir(shipped) and not o.isDir(real) then error("/" .. combine(path, "") .. ": Not a directory", 2) end
            table.sort(out)
            return out
        end
        local p = K.current
        if not can(p, path, false) then error(denied(path), 2) end
        local items = o.list(path)
        if not p or p.system or (p.admin and not appOf(p)) then return items end
        local out = {}
        for i = 1, #items do
            if can(p, combine(path, items[i]), false) then out[#out + 1] = items[i] end
        end
        return out
    end
    realfs.open = function(path, mode)
        if type(path) == "string" and type(mode) == "string" then
            local p = K.current
            local plain = mode:sub(1, 1) == "r" and not mode:find("+", 1, true)
            path = mine(path, (not plain) and (mode:sub(1, 1) == "a" and "a" or true))
            if not can(p, path, false) or (not plain and not can(p, path, true)) then
                return nil, denied(path)
            end
            if not plain and not guardWrite(p, path) then return nil, blocked(path) end
            if not plain then K.fsChanged = true end
        end
        return o.open(path, mode)
    end
    realfs.move = function(from, to)
        from, to = mine(from), mine(to, true)
        local p = K.current
        if not can(p, from, true) then error(denied(from), 2) end
        if not can(p, to, true) then error(denied(to), 2) end
        if essential(p, from) then error(keepOut(from), 2) end
        if not guardWrite(p, from) then error(blocked(from), 2) end
        if not guardWrite(p, to) then error(blocked(to), 2) end
        K.fsChanged = true
        return o.move(from, to)
    end
    realfs.copy = function(from, to)
        from, to = mine(from), mine(to, true)
        local p = K.current
        if not can(p, from, false) then error(denied(from), 2) end
        if not can(p, to, true) then error(denied(to), 2) end
        if not guardWrite(p, to) then error(blocked(to), 2) end
        K.fsChanged = true
        return o.copy(from, to)
    end
    if o.find then
        realfs.find = function(pattern)
            local p = K.current
            local found = o.find(pattern)
            if not p or p.system or (p.admin and not appOf(p)) then return found end
            local out = {}
            for i = 1, #found do
                if can(p, found[i], false) then out[#out + 1] = found[i] end
            end
            return out
        end
    end
end

local function patchOs()
    local o = orig.os
    for k, v in pairs(realos) do o[k] = v end
    -- Timers and alarms belong to whoever started them; only the owner gets the event.
    realos.startTimer = function(t)
        local id = o.startTimer(t)
        local p = K.current
        if p then K.timers[id] = p; p.timers[id] = true end
        return id
    end
    realos.cancelTimer = function(id)
        local p = K.current
        if p then
            if K.timers[id] ~= p then return end
            K.timers[id] = nil
            p.timers[id] = nil
        end
        return o.cancelTimer(id)
    end
    realos.setAlarm = function(t)
        local id = o.setAlarm(t)
        local p = K.current
        if p then p.alarms[id] = true end
        return id
    end
    -- Events a program queues come back to that program only, so one program
    -- can't fake key presses or clicks for another.
    realos.queueEvent = function(name, ...)
        local p = K.current
        if p then
            if type(name) ~= "string" then error("bad argument #1 (string expected, got " .. type(name) .. ")", 2) end
            return o.queueEvent("phoenix_event", p.pid, name, ...)
        end
        return o.queueEvent(name, ...)
    end
    -- A program can't just switch the computer off: whoever's using it is asked first.
    -- (Phoenix's own Shut down / Restart, and the Shell's commands, don't ask.)
    realos.shutdown = function()
        local p = K.current
        if p then
            if p.system or K.askPower(p, "shutdown") then K.power("shutdown") while true do cyield() end end
            return
        end
        return o.shutdown()
    end
    realos.reboot = function()
        local p = K.current
        if p then
            if p.system or K.askPower(p, "reboot") then K.power("reboot") while true do cyield() end end
            return
        end
        return o.reboot()
    end
    realos.setComputerLabel = function(label)
        local p = K.current
        if p and not (p.admin or p.system) then error("Access denied", 2) end
        return o.setComputerLabel(label)
    end
end

local function patchTerm()
    orig.term.native = realterm.native
    -- A program's "real screen" is its own window, never the whole display.
    realterm.native = function()
        local p = K.current
        if p then return p.baseTerm end
        return native
    end
end

local function patchDebug()
    local o = orig.debug
    for k, v in pairs(realdebug) do o[k] = v end
    local function restricted() local p = K.current return p and not p.system end
    local function block(name)
        if not o[name] then return end
        realdebug[name] = function(...)
            if restricted() then error("debug." .. name .. " is not available to programs", 2) end
            return o[name](...)
        end
    end
    for _, n in ipairs({ "setupvalue", "upvaluejoin", "setlocal", "sethook", "setmetatable", "setuservalue" }) do block(n) end
    if o.getupvalue then
        realdebug.getupvalue = function(f, i)
            if restricted() then return (o.getupvalue(f, i)) end -- the name only, never the value
            return o.getupvalue(f, i)
        end
    end
    if o.getlocal then
        realdebug.getlocal = function(a, b, c)
            if restricted() then
                if type(a) == "function" then return (o.getlocal(a, b)) end -- parameter names are harmless
                return nil
            end
            if c ~= nil then return o.getlocal(a, b, c) end
            return o.getlocal(a, b)
        end
    end
    if o.getregistry then
        -- Programs get a harmless scratch table instead of the real registry
        -- (CC's error-reporting code keeps a marker function in it).
        local fakeRegistry = {}
        realdebug.getregistry = function()
            if restricted() then return fakeRegistry end
            return o.getregistry()
        end
    end
    if o.getmetatable then
        realdebug.getmetatable = function(v)
            if restricted() then return getmetatable(v) end
            return o.getmetatable(v)
        end
    end
end

-- Downloads and websockets: the answer goes to the program that asked, not to every
-- program (one program could otherwise read another's downloads). Each request is
-- noted against the program making it; the matching event goes to that program.
K.httpWaiting, K.httpChecking, K.wsWaiting, K.wsOwners = {}, {}, {}, {}
local function patchHttp()
    local h = realG.http
    if type(h) ~= "table" then return end
    orig.http = {}
    for k, v in pairs(h) do orig.http[k] = v end
    local function note(list, url)
        local p = K.current
        if not p or type(url) ~= "string" then return end
        local q = list[url] or {}
        list[url] = q
        q[#q + 1] = p.pid
    end
    local function urlOf(a) return type(a) == "table" and a.url or a end
    local function wrap(name, list)
        local fn = orig.http[name]
        if type(fn) ~= "function" then return end
        h[name] = function(a, ...)
            note(list, urlOf(a))
            return fn(a, ...)
        end
    end
    for _, n in ipairs({ "request", "get", "post" }) do wrap(n, K.httpWaiting) end
    for _, n in ipairs({ "checkURL", "checkURLAsync" }) do wrap(n, K.httpChecking) end
    for _, n in ipairs({ "websocket", "websocketAsync" }) do wrap(n, K.wsWaiting) end
end

-- The program that asked for url (oldest waiting first), or nil.
local function asked(list, url)
    local q = type(url) == "string" and list[url]
    while q and #q > 0 do
        local pid = table.remove(q, 1)
        local p = K.procs[pid]
        if #q == 0 then list[url] = nil end
        if p and p.status == "alive" then return p end
    end
    if q then list[url] = nil end
end

local stringMeta
function K.patch()
    patchFs()
    patchOs()
    patchTerm()
    patchDebug()
    patchHttp()
    -- Stop programs reaching the shared string library through a string's metatable.
    stringMeta = getmetatable("")
    if type(stringMeta) == "table" then stringMeta.__metatable = false end
end

-- Put CraftOS back exactly as it was (used when leaving for recovery or after a crash).
function K.unpatch()
    for k, v in pairs(orig.fs) do realfs[k] = v end
    for k, v in pairs(orig.os) do realos[k] = v end
    for k, v in pairs(orig.term) do realterm[k] = v end
    for k, v in pairs(orig.debug) do realdebug[k] = v end
    if orig.http and type(realG.http) == "table" then for k, v in pairs(orig.http) do realG.http[k] = v end end
    if type(stringMeta) == "table" then stringMeta.__metatable = nil end
end

------------------------------------------------------------------ sandbox
local ccRequire = dofile("rom/modules/main/cc/require.lua").make
local hidden = { _G = true, shell = true, multishell = true, require = true, package = true, sys = true }

-- require/package for a program. `base` is the sandbox env the standard libraries come from.
local function makeRequire(e, dir, base)
    local req, pkg = privileged(ccRequire, e, dir)
    for k in pairs(pkg.loaded) do
        -- Never hand out the shared tables; give the program's own copies.
        if k == "_G" then pkg.loaded[k] = base elseif k ~= "package" then pkg.loaded[k] = base[k] end
    end
    pkg.path = "/lib/?.lua;/lib/?/init.lua;" .. pkg.path
    return req, pkg
end

local function copyTable(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

function K.makeEnv(p, dir)
    local env = {}
    for k, v in pairs(realG) do
        if not hidden[k] then
            if type(v) == "table" then env[k] = copyTable(v) else env[k] = v end
        end
    end
    env._G = env

    local rload, rloadfile = realG.load, realG.loadfile
    env.load = function(chunk, name, mode, e)
        if e == nil then e = env end
        return rload(chunk, name, "t", e)
    end
    env.loadstring = function(chunk, name) return rload(chunk, name, "t", env) end
    env.loadfile = function(path, mode, e)
        if type(mode) == "table" and e == nil then e = mode end
        return rloadfile(path, "t", e or env)
    end
    env.dofile = function(path)
        local fn, err = env.loadfile(path)
        if not fn then error(err, 2) end
        return fn()
    end
    if realG.getfenv then
        local rget, rset = realG.getfenv, realG.setfenv
        -- Phoenix's own code runs in environments that hold `sys` (the whole system:
        -- accounts, kernel, windows). A program asking for the environment of
        -- anything like that, or of CraftOS itself, gets its own instead.
        -- (CraftOS's own APIs, loaded with os.loadAPI, run in tables that fall back to
        -- the real globals: those are shared by every program, so they're private too.)
        local rgetmeta = orig.debug.getmetatable or getmetatable
        local function private(t)
            if t == realG then return true end
            if type(t) ~= "table" then return false end
            if rawget(t, "sys") == sys then return true end
            local mt = rgetmeta(t)
            return type(mt) == "table" and rawget(mt, "__index") == realG
        end
        env.getfenv = function(f)
            if f == nil then f = 1 end
            if type(f) == "number" and f > 0 then f = f + 1 end
            local t = rget(f)
            if private(t) then return env end
            return t
        end
        -- setfenv only on the program's own code: never CraftOS's, Phoenix's or built-in
        -- functions (they're shared by every program: changing one breaks the computer)
        local rinfo = orig.debug.getinfo
        local function shared(fn)
            if type(fn) ~= "function" or not rinfo then return false end
            local ok, i = pcall(rinfo, fn, "S")
            if not ok or type(i) ~= "table" then return true end
            local src = tostring(i.source or "")
            if i.what == "C" or src:find("<python>", 1, true) then return true end
            for _, pre in ipairs({ "@/rom/", "@rom/", "@/system/", "@system/", "@/lib/", "@lib/", "@/apps/", "@apps/", "@bios", "=bios", "@/startup", "@startup" }) do
                if src:sub(1, #pre) == pre then return true end
            end
            return false
        end
        env.setfenv = function(f, t)
            if type(f) == "number" and f > 0 then f = f + 1 end
            if type(f) == "function" and shared(f) then error("setfenv: not permitted on system functions", 2) end
            if private(rget(f)) then error("setfenv: not permitted on system functions", 2) end
            if private(t) then error("setfenv: not permitted", 2) end
            return rset(f, t)
        end
    end

    -- CraftOS's settings file is per user under Phoenix: settings.save() and
    -- settings.load() with no path use /usr/<name>/.config/settings, which the user
    -- can write (most users can't write the root of the disk).
    if env.settings and realG.settings then
        local userSettings = "/usr/" .. tostring(p.user) .. "/.config/settings"
        env.settings.save = function(path) return realG.settings.save(path or userSettings) end
        env.settings.load = function(path) return realG.settings.load(path or userSettings) end
    end

    -- System volume: every sound a program plays on a speaker attached to this
    -- computer has its volume multiplied by the user's system volume (0 when
    -- muted). Programs keep their own volume controls; this sits on top.
    if env.peripheral and realG.peripheral then
        local rp = realG.peripheral
        local VOLUME_ARG = { playNote = 2, playSound = 2, playAudio = 2 }
        local function isSpeaker(name)
            if rp.hasType then return rp.hasType(name, "speaker") == true end
            return rp.getType(name) == "speaker"
        end
        local function adjust(method, args)
            local i = VOLUME_ARG[method]
            local master = K.masterVolume()
            if not i or master >= 1 then return args end
            local v = tonumber(args[i]) or 1
            args[i] = math.max(0, math.min(3, v * master))
            if args.n < i then args.n = i end
            return args
        end
        local function wrapSpeaker(name, w)
            if type(w) ~= "table" or not isSpeaker(name) then return w end
            local out = {}
            for k, f in pairs(w) do out[k] = f end
            for method in pairs(VOLUME_ARG) do
                local f = w[method]
                if type(f) == "function" then
                    out[method] = function(...)
                        local a = adjust(method, table.pack(...))
                        return f(table.unpack(a, 1, a.n))
                    end
                end
            end
            return setmetatable(out, getmetatable(w)) -- keeps peripheral.getName working
        end
        env.peripheral.wrap = function(name) return wrapSpeaker(name, rp.wrap(name)) end
        env.peripheral.find = function(ty, filter)
            local found = {}
            for _, name in ipairs(rp.getNames()) do
                local match = rp.hasType and rp.hasType(name, ty) or rp.getType(name) == ty
                if match then
                    local w = env.peripheral.wrap(name)
                    if filter == nil or filter(name, w) then found[#found + 1] = w end
                end
            end
            return table.unpack(found)
        end
        env.peripheral.call = function(name, method, ...)
            if VOLUME_ARG[method] and isSpeaker(name) then
                local a = adjust(method, table.pack(...))
                return rp.call(name, method, table.unpack(a, 1, a.n))
            end
            return rp.call(name, method, ...)
        end
    end

    -- os.run and os.loadAPI normally reach for the shared globals; these stay inside the sandbox.
    env.os.run = function(tEnv, path, ...)
        if type(tEnv) ~= "table" or type(path) ~= "string" then error("bad argument to os.run", 2) end
        setmetatable(tEnv, { __index = env })
        local fn, err = rloadfile(path, "t", tEnv)
        if not fn then
            if err and err ~= "" then printError(err) end
            return false
        end
        local ok, e = pcall(fn, ...)
        if not ok then
            if e and e ~= "" then printError(e) end
            return false
        end
        return true
    end
    env.os.loadAPI = function(path)
        if type(path) ~= "string" then error("bad argument #1 (string expected)", 2) end
        local name = combine(path, ""):match("([^/]+)$"):gsub("%.lua$", "")
        local t = setmetatable({}, { __index = env })
        local fn, err = rloadfile(path, "t", t)
        if not fn then printError(err) return false end
        local ok, e = pcall(fn)
        if not ok then printError(e) return false end
        local api = {}
        for k, v in pairs(t) do if k ~= "_ENV" then api[k] = v end end
        env[name] = api
        return true
    end
    env.os.unloadAPI = function(name)
        if name ~= "_G" and type(env[name]) == "table" then env[name] = nil end
    end

    local function req(e, d) return makeRequire(e, d, env) end
    env.shell, p.shellCtl = sys.shelllib.make(env, dir, req)
    env.require, env.package = req(env, combine(dir or "", ""))
    env.phoenix = K.makeApi(p)
    return env
end

------------------------------------------------------------------ processes
local function nullTerm()
    local w, h = native.getSize()
    return window.create(native, 1, 1, w, h, false)
end

-- The Lua files at the top of a person's private copy of an app (/usr/<user>/.appdata/<app>).
function K.appDataLua(user, id)
    local dir, out = "/usr/" .. user .. "/.appdata/" .. id, {}
    if orig.fs.isDir(dir) then
        for _, name in ipairs(orig.fs.list(dir)) do
            if name:match("%.lua$") and not orig.fs.isDir(dir .. "/" .. name) then out[name] = true end
        end
    end
    return out
end

-- After a program from Add Program closes: if it downloaded a new Lua program, it was
-- probably an installer. Offer to make what it downloaded the app's program.
local function installerCheck(p)
    local snap = p.appSnap
    local app = snap and K.apps and K.apps[snap.id]
    if not app or not K.session or K.session.name ~= p.user or not K.session.admin then return end
    local new = {}
    for name in pairs(K.appDataLua(p.user, snap.id)) do
        if not snap.files[name] and name ~= "main.lua" then new[#new + 1] = name end
    end
    if #new == 0 then return end
    table.sort(new)
    local file = new[1]
    sys.wm.notify({
        title = app.name .. " was an installer?",
        text = app.name .. " downloaded " .. file .. ". Is that the actual program? Use it from now on and "
            .. app.name .. " opens " .. file .. " instead.",
        buttons = {
            { "Use " .. file, function()
                local ok, err = K.adoptProgram(snap.id, p.user, file)
                if not ok then sys.wm.alert(app.name, tostring(err)) end
            end },
            { "No" },
        },
    })
end

-- Make a program an installer downloaded the app's own program: it moves into the
-- app's folder (so it's there for everyone, and goes when the app's removed), the
-- installer is kept as installer.lua, and main.lua starts the program.
function K.adoptProgram(id, user, file)
    local app = K.apps and K.apps[id]
    if not app or app.dir:sub(1, 5) ~= "/opt/" or type(file) ~= "string" or not file:match("^[%w%._%-]+%.lua$") then
        return nil, "Can't do that"
    end
    local from = "/usr/" .. user .. "/.appdata/" .. id .. "/" .. file
    if not orig.fs.exists(from) then return nil, file .. " isn't there any more" end
    return privileged(function()
        local dir = app.dir
        if orig.fs.exists(dir .. "/" .. file) then orig.fs.delete(dir .. "/" .. file) end
        orig.fs.move(from, dir .. "/" .. file)
        if not orig.fs.exists(dir .. "/installer.lua") then orig.fs.move(dir .. "/main.lua", dir .. "/installer.lua") end
        local f = orig.fs.open(dir .. "/main.lua", "w")
        f.write("-- " .. app.name .. ": runs " .. file .. ", which its installer (installer.lua) downloaded.\n"
            .. "shell.run(" .. ("%q"):format(dir .. "/" .. file) .. ", ...)\n")
        f.close()
        -- remember it, so it isn't offered again
        local cf = orig.fs.open(dir .. "/app.cfg", "r")
        local cfg = cf and textutils.unserialize(cf.readAll() or "")
        if cf then cf.close() end
        if type(cfg) == "table" then
            cfg.installer = "installer.lua"
            local w = orig.fs.open(dir .. "/app.cfg", "w")
            w.write(textutils.serialize(cfg))
            w.close()
        end
        K.log("INFO", app.name .. " now runs " .. file .. " (downloaded by its installer)")
        K.scanApps()
        if sys.desktop then pcall(sys.desktop.refresh) end
        return true
    end)
end

local function finish(p, ok, err)
    if p.status == "dead" then return end
    p.status = "dead"
    -- it was waiting on a security box: close the box and free the way for the next
    local mo = K.modalOwner
    if mo and mo.p == p then
        K.modalBusy, K.modalOwner = false, nil
        local d = mo.dialog and K.procs[mo.dialog]
        if d then K.kill(d) end
    end
    if p.appSnap then pcall(installerCheck, p) end
    for id in pairs(p.timers) do
        K.timers[id] = nil
        orig.os.cancelTimer(id)
    end
    for id in pairs(p.alarms) do orig.os.cancelAlarm(id) end
    if p.win then sys.wm.destroy(p.win) end
    K.procs[p.pid] = nil
    if K.media and K.media.pid == p.pid then K.media = nil end
    if not ok and not p.killed then
        local msg = tostring(err)
        if msg ~= "Terminated" then
            K.log("ERROR", p.name .. " (pid " .. p.pid .. ", " .. p.user .. ") crashed: " .. msg)
            sys.wm.alert("Program error", p.name .. " stopped working.\n\n" .. msg)
        end
    end
end

-- Give a process one event (or its start-up arguments) and let it run until it next waits.
-- Programs from before CC:Tweaked 1.16 compare key numbers from the old (LWJGL)
-- keyboard codes; Add Program spots them and Phoenix hands them those codes.
local OLDKEYS = {
    [256] = 1, [45] = 12, [61] = 13, [259] = 14, [258] = 15, [91] = 26, [93] = 27, [257] = 28,
    [341] = 29, [59] = 39, [39] = 40, [96] = 41, [340] = 42, [92] = 43, [44] = 51, [46] = 52,
    [47] = 53, [344] = 54, [342] = 56, [32] = 57, [280] = 58, [300] = 87, [301] = 88,
    [345] = 157, [346] = 184, [268] = 199, [265] = 200, [266] = 201, [263] = 203, [262] = 205,
    [269] = 207, [264] = 208, [267] = 209, [260] = 210, [261] = 211,
}
do
    local row = { "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM" }
    local start = { 16, 30, 44 }
    for r, letters in ipairs(row) do
        for i = 1, #letters do OLDKEYS[letters:byte(i)] = start[r] + i - 1 end
    end
    for d = 1, 9 do OLDKEYS[48 + d] = d + 1 end
    OLDKEYS[48] = 11
    for f = 1, 10 do OLDKEYS[289 + f] = 58 + f end
end
K.OLDKEYS = OLDKEYS

function K.resume(p, ...)
    if p.status ~= "alive" then return end
    local ev = ...
    if p.oldKeys and (ev == "key" or ev == "key_up") then
        local _, code, held = ...
        return K.resume2(p, ev, OLDKEYS[code] or code, held)
    end
    return K.resume2(p, ...)
end

function K.resume2(p, ...)
    local ev = ...
    if p.filter ~= nil and ev ~= p.filter and ev ~= "terminate" then return end
    local prevProc = K.current
    local prevTerm = realterm.redirect(p.term)
    K.current = p
    local t0 = epoch("utc")
    local res = tpack(cresume(p.co, ...))
    local spent = epoch("utc") - t0
    p.cpu = p.cpu + spent
    if not prevProc then K.procCpu = K.procCpu + spent end -- not counted twice when nested
    K.current = prevProc
    p.term = realterm.current()
    realterm.redirect(prevTerm)
    if not res[1] then
        finish(p, false, res[2])
    elseif cstatus(p.co) == "dead" then
        finish(p, true)
    else
        p.filter = res[2]
    end
end

function K.kill(p)
    if not p or p.status ~= "alive" then return false end
    p.killed = true
    finish(p, true)
    return true
end

-- The function a program process starts in: load the file and run it like a shell would.
local function programMain(p, path, hold)
    return function(...)
        local e = setmetatable(p.shellCtl.programEnv(path, path, ...), { __index = p.env })
        local fn, err = realG.loadfile(path, "t", e)
        if not fn then error(err, 0) end
        p.shellCtl.push(path)
        -- error() with no message is how plenty of old programs quit (Stacker's
        -- game over): like CraftOS's shell, that's just the program ending
        local ok, err = pcall(fn, ...)
        if not ok and err ~= nil and err ~= "" then error(err, 0) end
        -- an installer that just downloaded the real program: Phoenix's offer to use
        -- it comes next, so no "press any key" first
        if hold and p.appSnap then
            for name in pairs(K.appDataLua(p.user, p.appSnap.id)) do
                if not p.appSnap.files[name] and name ~= "main.lua" then hold = false break end
            end
        end
        if hold then
            print()
            term.setTextColour(colors.lightGray)
            print("Program finished. Press any key to close.")
            os.pullEvent("key")
        end
    end
end

-- K.spawn({ path = , args = {}, name = , window = { title, w, h, ... }, dir = , hold = })
-- Kernel code may also pass fn = function() ... end and system = true.
-- A program can only start processes as its own user; rights never go up.
function K.spawn(o)
    local parent = K.current
    local trusted = not parent or parent.system
    local s = K.session
    local p = {
        pid = nextPid, name = type(o.name) == "string" and o.name or "process", app = o.app, path = o.path,
        status = "alive", cpu = 0, timers = {}, alarms = {}, started = epoch("utc"),
        oldKeys = o.oldKeys == true,
    }
    if trusted then
        p.user = o.user or (s and s.name) or "system"
        p.admin = o.admin
        if p.admin == nil then p.admin = s and s.admin or false end
        p.system = o.system and true or false
    else
        p.user, p.admin, p.system = parent.user, parent.admin, false
    end
    if not p.system and not s then return nil, "Nobody is signed in" end
    -- an Ember Store app's own folder, for files it reads by a relative name (patchFs)
    if parent and parent.appHome then p.appHome = parent.appHome end
    local app = type(o.app) == "string" and K.apps and K.apps[o.app]
    if app and app.dir:sub(1, 5) == "/opt/" then p.appHome = app.runDir or app.dir end
    if trusted and type(o.appHome) == "string" then p.appHome = o.appHome end
    -- a program in an app's folder started some other way (opened from Files, say)
    -- belongs to that app too, so whatever it downloads stays with the app
    if not p.appHome and type(o.path) == "string" then
        local id = combine(o.path, ""):match("^opt/([^/]+)/")
        if id then p.appHome = "/opt/" .. id end
    end
    -- a program from Add Program might just be an installer: note what Lua files it
    -- has so far, to spot the program it downloads (see installerCheck)
    if app and app.source and not app.installer and s and p.appHome then
        p.appSnap = { id = o.app, files = K.appDataLua(s.name, o.app) }
    end

    local main
    if o.fn and trusted then
        main = o.fn
    else
        if type(o.path) ~= "string" then return nil, "No program given" end
        if not can(p, o.path, false) then return nil, denied(o.path) end
        if not orig.fs.exists(o.path) or orig.fs.isDir(o.path) then return nil, "No such program" end
    end
    nextPid = nextPid + 1

    if o.window then
        p.win = sys.wm.create(p, o.window)
        p.baseTerm = p.win.term
    else
        p.baseTerm = nullTerm()
    end
    p.term = p.baseTerm
    if not main then
        local home = "usr/" .. p.user
        -- an app's programs start at their own private top of the drive, as they would on
        -- a plain computer (so a relative save, like an installer's download, stays there)
        local dir = type(o.dir) == "string" and o.dir or p.appHome or (orig.fs.isDir(home) and home or "")
        p.env = K.makeEnv(p, dir)
        main = programMain(p, o.path, o.hold)
    end
    p.co = ccreate(main)
    K.procs[p.pid] = p
    local args = o.args or {}
    local starter = K.current
    K.resume(p, tunpack(args, 1, args.n or #args))
    -- the new program ended the one that started it: that one stops here, not later
    if starter and starter.status == "dead" and K.current == starter then error("Terminated", 0) end
    return p.pid
end

local MODAL_KEEP = {
    timer = true, alarm = true, http_success = true, http_failure = true, http_check = true,
    websocket_success = true, websocket_failure = true, websocket_message = true, websocket_closed = true,
    modem_message = true, rednet_message = true, task_complete = true, phoenix_fs = true,
    speaker_audio_empty = true, redstone = true, peripheral = true, peripheral_detach = true, disk = true, disk_eject = true,
}

-- Show a system dialog for process p and wait (inside p) until it's answered.
-- build(form, w, h, finish) fills the dialog; finish(value) closes it and becomes
-- the result. Closing the window gives nil. One dialog at a time across the system.
function K.modal(p, window, build, stillNeeded)
    -- only from inside that program (its own coroutine, or one it runs, like the Lua
    -- prompt or a Shell tab): that's what gets paused while the box is up
    if K.current ~= p or not K.session or coroutine.running() == nil then return nil end
    while K.modalBusy do
        -- the one asking (or its box) has gone without answering: don't stay jammed
        local o = K.modalOwner
        if not o or o.p.status ~= "alive" or (o.dialog and not K.procs[o.dialog]) then
            K.modalBusy, K.modalOwner = false, nil
            break
        end
        cyield()
        if stillNeeded and not stillNeeded() then return nil, "skip" end
    end
    K.modalBusy = true
    K.modalOwner = { p = p }
    local answer, answered
    local ui = sys.ui
    local pid = privileged(K.spawn, {
        name = "Phoenix Security", system = true,
        window = { title = window.title or "Phoenix Security", w = window.w or 40, h = window.h or 12, resizable = false },
        fn = function()
            local t = term.current()
            local w, h = t.getSize()
            local form = ui.form(t)
            local function finish(v)
                answer, answered = v, true
                form.done = true
                orig.os.queueEvent("phoenix_event", p.pid, "phoenix_modal")
            end
            build(form, w, h, finish, t)
            ui.run(form)
        end,
    })
    K.modalOwner.dialog = pid
    local dialog = K.procs[pid]
    if dialog and dialog.win then sys.wm.focusWindow(dialog.win) end
    -- the program waits here: events meant for it meanwhile (its timers, downloads,
    -- network messages) are handed back once the box is answered, not lost
    local held = {}
    while not answered and dialog and dialog.status == "alive" do
        local ev = tpack(cyield())
        if MODAL_KEEP[ev[1]] then held[#held + 1] = ev end
    end
    K.modalBusy, K.modalOwner = false, nil
    for _, ev in ipairs(held) do realos.queueEvent(tunpack(ev, 1, ev.n)) end
    return answer
end

-- Who's asking, for dialogs: the program's name, or "script.lua (in Shell)".
local function asker(p)
    local who = p.name or "A program"
    local prog = p.shellCtl and p.shellCtl.running and p.shellCtl.running()
    -- (an app's own main.lua is the app itself, not a program run inside it)
    if type(prog) == "string" and combine(prog, "") ~= combine(p.path or "", "") then
        who = combine(prog, ""):match("([^/]+)$") .. " (in " .. who .. ")"
    end
    return who
end

-- Ask whether process p may change a protected system file. The program waits here
-- until the person answers. The answer lasts for the rest of that run of the program,
-- so one writing lots of files only asks once; running it again asks again.
function K.askSystemWrite(p, path)
    local run = K.runId(p)
    local function decided()
        local d = p.sysDecision
        return d and d.run == run and d
    end
    local shown = "/" .. combine(path, "")
    local ui = sys.ui
    local who = asker(p)
    local head = ui.wrap(who .. " wants to change a system file:", 34)
    local tail = ui.wrap("Changing system files can break Phoenix OS, and updates may undo it. "
        .. "Only allow this if you trust the program.", 34)
    local answer, why = K.modal(p, { w = 40, h = #head + #tail + 9 }, function(form, w, h, finish)
        local y = 2
        for _, l in ipairs(head) do form:add(ui.label({ x = 3, y = y, text = l })) y = y + 1 end
        form:add(ui.label({ x = 3, y = y + 1, text = ui.fit(shown, w - 4), fg = colors.orange }))
        y = y + 3
        for _, l in ipairs(tail) do form:add(ui.label({ x = 3, y = y, text = l, fg = colors.gray })) y = y + 1 end
        -- Block is added first so it has the keyboard: Enter means no.
        form:add(ui.button({
            x = w - 10, y = h - 1, w = 9, text = "Block",
            bg = colors.blue, fg = colors.white, onClick = function() finish(false) end,
        }))
        form:add(ui.button({ x = w - 20, y = h - 1, w = 9, text = "Allow", onClick = function() finish(true) end }))
    end, function() return not decided() end)
    if why == "skip" then return decided().ok end
    local ok = answer == true -- closing the box counts as Block
    p.sysDecision = { run = run, ok = ok }
    K.log(ok and "WARN" or "INFO", (ok and "Allowed " or "Blocked ") .. who .. " (" .. p.user .. ") changing " .. shown)
    return ok
end

-- A program wants to shut down or restart the computer: ask whoever's using it.
function K.askPower(p, action)
    local ui = sys.ui
    local verb = action == "reboot" and "restart" or action == "logoff" and "sign you out of" or "shut down"
    local head = ui.wrap(asker(p) .. " wants to " .. verb .. " the computer.", 34)
    local tail = ui.wrap("Anything not saved in other programs will be lost.", 34)
    local answer = K.modal(p, { title = "Phoenix", w = 40, h = #head + #tail + 6 }, function(form, w, h, finish)
        local y = 2
        for _, l in ipairs(head) do form:add(ui.label({ x = 3, y = y, text = l })) y = y + 1 end
        y = y + 1
        for _, l in ipairs(tail) do form:add(ui.label({ x = 3, y = y, text = l, fg = colors.gray })) y = y + 1 end
        local label = action == "reboot" and "Restart" or action == "logoff" and "Sign out" or "Shut down"
        -- Cancel has the keyboard: Enter means no
        form:add(ui.button({ x = w - 10, y = h - 1, w = 9, text = "Cancel", bg = colors.blue, fg = colors.white,
            onClick = function() finish(false) end }))
        form:add(ui.button({ x = w - 22, y = h - 1, w = 11, text = label, onClick = function() finish(true) end }))
    end)
    K.log("INFO", asker(p) .. (answer and " was allowed to " or " was stopped from ") .. verb .. " the computer")
    return answer == true
end

-- User Account Control: a standard user's program asks for administrator rights.
-- An administrator types their name and password; if it's right, that program (and
-- anything it starts) runs as an administrator until it closes. Admin programs still
-- get the boot guard's Allow / Block for system files.
local MAX_TRIES = 3
function K.elevate(p, reason)
    if p.admin or p.system then return true end
    if p.noElevate then return false, "Administrator rights were refused" end
    local ui = sys.ui
    local who = asker(p)
    local head = ui.wrap(who .. " needs an administrator to:", 34)
    reason = type(reason) == "string" and reason ~= "" and reason or "make changes to this computer"
    local what = ui.wrap(reason, 34)
    while #what > 3 do what[#what] = nil end
    local admins = privileged(function()
        local out = {}
        for _, u in ipairs(sys.users.list()) do if u.admin then out[#out + 1] = u.name end end
        return out
    end)
    local tries = 0
    local result = K.modal(p, { title = "Administrator needed", w = 40, h = #head + #what + 12 }, function(form, w, h, finish)
        local y = 2
        for _, l in ipairs(head) do form:add(ui.label({ x = 3, y = y, text = l })) y = y + 1 end
        y = y + 1
        for _, l in ipairs(what) do form:add(ui.label({ x = 3, y = y, text = l, fg = colors.orange })) y = y + 1 end
        y = y + 1
        form:add(ui.label({ x = 3, y = y, text = "Admin", fg = colors.gray }))
        local name = form:add(ui.input({ x = 13, y = y, w = w - 15, value = #admins == 1 and admins[1] or "" }))
        form:add(ui.label({ x = 3, y = y + 2, text = "Password", fg = colors.gray }))
        local pass = form:add(ui.input({ x = 13, y = y + 2, w = w - 15, mask = "\7" }))
        local msg = form:add(ui.label({ x = 3, y = y + 3, w = w - 4, text = "", fg = colors.red }))
        local function go()
            local n = (name.value or ""):lower():gsub("%s", "")
            local u = privileged(sys.users.verify, n, pass.value)
            if u and u.admin then
                finish(n)
                return
            end
            tries = tries + 1
            K.log("WARN", "Failed administrator sign-off for " .. who .. " (" .. p.user .. ") as " .. n)
            if tries >= MAX_TRIES then finish(false) return end
            local wait = privileged(sys.users.lockedFor, n)
            msg.text = u and (n .. " isn't an administrator")
                or (wait and ("Too many tries. Wait " .. wait .. "s") or "That name or password isn't right")
            pass:set("")
            form:setFocus(pass)
        end
        name.onEnter = function() form:setFocus(pass) end
        pass.onEnter = go
        form:add(ui.button({ x = w - 10, y = h - 1, w = 9, text = "Yes", bg = colors.blue, fg = colors.white, onClick = go }))
        form:add(ui.button({ x = w - 20, y = h - 1, w = 9, text = "No", onClick = function() finish(false) end }))
        form:setFocus(#admins == 1 and pass or name)
    end)
    if type(result) ~= "string" then
        if result == false and tries >= MAX_TRIES then p.noElevate = true end
        return false, "Administrator rights were refused"
    end
    p.admin, p.elevatedBy = true, result
    K.log("WARN", result .. " gave administrator rights to " .. who .. " (" .. p.user .. ") to " .. reason)
    return true
end

-- Phoenix's own updater. It only installs from the official repository: the file
-- list is downloaded again here rather than taken from the caller, and writing is
-- trusted only while no other code can run (there are no waits while writing).
local OFFICIAL = "https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/"
function K.installUpdate(p, info, progress)
    if not (p.admin or p.system) then return nil, "Only administrators can install updates" end
    if type(info) ~= "table" or type(info.base) ~= "string" or info.base:sub(1, #OFFICIAL) ~= OFFICIAL
        or info.base:find("..", 1, true) or not info.base:match("/$") then
        return nil, "Updates can only come from the Phoenix OS repository"
    end
    local okU, U = pcall(privileged, K.loadUpdater)
    if not okU or type(U) ~= "table" then return nil, "The updater is missing" end
    local res = http.get(info.base .. "manifest.txt")
    if not res then return nil, "Couldn't reach the update server" end
    local text = res.readAll()
    res.close()
    local m = U.parse(text)
    if #m.files == 0 then return nil, "The update file list is empty" end
    local real = { base = info.base, manifest = text, files = m.files, hashes = m.hashes, current = U.installed(),
        full = info.full == true }
    local cb = type(progress) == "function" and function(...) pcall(progress, ...) end or nil
    local got, err = U.download(real, cb)
    if not got then return nil, err end
    p.sysTrust = true
    local ok, r1, r2 = pcall(U.apply, real, got)
    p.sysTrust = nil
    if not ok then return nil, r1 end
    return r1, r2
end

K.busy, K.procCpu = 0, 0
K.fsWatchers = {} -- processes told ("phoenix_fs") when files change -- milliseconds the computer has spent working, and how much of it in programs

function K.list()
    local out = {}
    for _, p in pairs(K.procs) do out[#out + 1] = p end
    tsort(out, function(a, b) return a.pid < b.pid end)
    return out
end

------------------------------------------------------------------ apps
-- Every folder in /apps with an app.cfg is an installed app.
-- Apps are folders holding app.cfg + main.lua: built-in ones in /apps, installed
-- programs in /opt. An app goes in the Start menu's "Programs" sub-menu unless its
-- app.cfg names another group (group = "Utilities") or none (group = false).
-- An app's settings come from its own app.cfg, which anyone could have written: tidy
-- anything Phoenix leans on, so one bad file can't stop the desktop drawing.
local function goodIcon(icon)
    if type(icon) ~= "table" or #icon == 0 then return false end
    local width
    for _, row in ipairs(icon) do
        if type(row) ~= "table" or type(row[1]) ~= "string" or type(row[2]) ~= "string" or type(row[3]) ~= "string" then return false end
        if #row[1] ~= #row[2] or #row[1] ~= #row[3] or #row[1] == 0 then return false end
        if not (row[2]:match("^[0-9a-fA-F_X]+$") and row[3]:match("^[0-9a-fA-F_X]+$")) then return false end
        width = width or #row[1]
        if #row[1] ~= width then return false end
    end
    return true
end
function K.cleanApp(app)
    app.order = tonumber(app.order)
    if type(app.group) ~= "string" and app.group ~= false and app.group ~= nil then app.group = nil end
    if app.icon ~= nil and not goodIcon(app.icon) or app.iconBig ~= nil and not goodIcon(app.iconBig) then
        -- a broken icon: its letter tile instead
        local ok, icons = pcall(dofile, "/lib/icons.lua")
        if ok and type(icons) == "table" and icons.letter then
            local okL, small, big = pcall(icons.letter, app.name)
            if okL then app.icon, app.iconBig = small, big else app.icon, app.iconBig = nil, nil end
        else
            app.icon, app.iconBig = nil, nil
        end
    end
    for _, k in ipairs({ "w", "h", "minW", "minH" }) do
        if app[k] ~= nil and type(app[k]) ~= "number" then app[k] = tonumber(app[k]) end
    end
end

function K.scanApps()
    K.apps, K.appOrder = {}, {}
    for _, root in ipairs({ "/apps", "/opt" }) do
        if orig.fs.isDir(root) then
            for _, id in ipairs(orig.fs.list(root)) do
                local dir = root .. "/" .. id
                local cfg = dir .. "/app.cfg"
                if not K.apps[id] and orig.fs.exists(cfg) then
                    local f = orig.fs.open(cfg, "r")
                    local app = textutils.unserialize(f.readAll() or "")
                    f.close()
                    -- no main.lua: only an app kept on a floppy disk is still an app
                    if not orig.fs.exists(dir .. "/main.lua") and not (root == "/opt" and type(app) == "table" and type(app.floppy) == "table") then
                        app = nil
                    end
                    -- Shell tools (from the Ember Store) are commands, not apps
                    if type(app) == "table" and type(app.name) == "string" and not app.tool then
                        app.id, app.dir = id, dir
                        K.cleanApp(app)
                        if app.group == nil then app.group = "Programs" end
                        if app.group == false then app.group = nil end
                        K.apps[id] = app
                        K.appOrder[#K.appOrder + 1] = app
                    end
                end
            end
        end
    end
    tsort(K.appOrder, function(a, b)
        local oa, ob = a.order or 100, b.order or 100
        if oa ~= ob then return oa < ob end
        return a.name < b.name
    end)
end

function K.launchApp(id, args)
    local app = K.apps[id]
    if not app then return nil, "No such app" end
    if app.single then
        for _, p in pairs(K.procs) do
            if p.app == id and p.win then
                sys.wm.focusWindow(p.win)
                return p.pid
            end
        end
    end
    -- an app kept on a floppy disk: runs from the floppy, if it's in a drive
    app.runDir = nil
    if type(app.floppy) == "table" then
        for _, side in ipairs(peripheral.getNames()) do
            if peripheral.getType(side) == "drive" and realG.disk and realG.disk.hasData(side) and realG.disk.getID(side) == app.floppy.id then
                local there = "/" .. realG.disk.getMountPath(side) .. "/phoenix-apps/" .. id
                if orig.fs.exists(there .. "/main.lua") then app.runDir = there end
            end
        end
        if not app.runDir then
            local label = type(app.floppy.label) == "string" and ('"' .. app.floppy.label .. '" ') or ""
            sys.wm.alert(app.name, app.name .. " is on a floppy disk. Put the floppy " .. label .. "in a disk drive to open it.")
            return nil, "The floppy disk isn't in a drive"
        end
    end
    -- an Ember Store app starts in its own folder, as it would on a plain computer
    local dir = app.runDir or (app.dir:sub(1, 5) == "/opt/" and combine(app.dir, "") or nil)
    -- Programs added from Pastebin or a link were written for a plain 51x19 computer
    -- and often draw on every row of it, so they get exactly that much room (or as
    -- much of the screen as there is, on a standard computer).
    local w, h, exact = app.w, app.h, nil
    local hold, oldKeys
    if app.source and dir then
        -- an old program: compares keys with old key numbers and never uses keys.*
        -- (app.cfg can say oldKeys = true or false to overrule the guess)
        if app.oldKeys == nil then
            local f = orig.fs.open((app.runDir or app.dir) .. "/main.lua", "r")
            local code = f and f.readAll() or ""
            if f then f.close() end
            local old = false
            if not code:find("keys%.") and not code:find("keys%[") then
                for _, n in ipairs({ "200", "208", "203", "205", "28", "57", "14" }) do
                    if code:find("==%s*" .. n .. "%f[^%d]") then old = true break end
                end
            end
            app.oldKeys = old
        end
        w, h, exact, hold, oldKeys = 53, 21, true, true, app.oldKeys == true
    end
    -- arguments set in Add Program, for command-line programs
    if app.source and dir and type(app.args) == "string" and app.args:match("%S") and (not args or (args.n or #args) == 0) then
        local list = {}
        for a in app.args:gmatch("%S+") do list[#list + 1] = a end
        list.n = #list
        args = list
    end
    return K.spawn({
        path = (app.runDir or app.dir) .. "/main.lua", name = app.name, app = id, args = args, dir = dir, hold = hold, oldKeys = oldKeys,
        window = { title = app.name, w = w, h = h, minW = app.minW, minH = app.minH, maximised = app.maximised,
            resizable = app.resizable, style = app.style, game = app.group == "Games", exact = exact },
    })
end

-- A Shell that runs inside an installed program's own private drive, the way that
-- program sees it: "tank.lua" there is the one the program downloaded.
function K.openAppShell(id)
    local app, sh = K.apps[id], K.apps.shell
    if not app or not sh or app.dir:sub(1, 5) ~= "/opt/" then return nil end
    return K.spawn({
        path = sh.dir .. "/main.lua", name = "Shell (" .. app.name .. ")", app = "shell", appHome = app.dir, dir = app.dir,
        window = { title = "Shell: " .. app.name, w = sh.w, h = sh.h, minW = sh.minW, minH = sh.minH },
    })
end

------------------------------------------------------------------ monitors
-- /etc/display.cfg: { [side] = { mode = "off" | "mirror" | "extend", pos = "right" | "left" } }
local DISPLAY = "/etc/display.cfg"
function K.displayConfig()
    return privileged(function()
        if not orig.fs.exists(DISPLAY) then return {} end
        local f = orig.fs.open(DISPLAY, "r")
        local cfg = textutils.unserialize(f.readAll() or "")
        f.close()
        return type(cfg) == "table" and cfg or {}
    end)
end

function K.setDisplay(side, c)
    local cfg = K.displayConfig()
    cfg[side] = c
    privileged(function()
        local f = orig.fs.open(DISPLAY, "w")
        f.write(textutils.serialize(cfg))
        f.close()
    end)
    sys.wm.setupMonitors()
end

------------------------------------------------------------------ opening files
-- Which app opens which kind of file. Anything not listed opens in the Text Viewer;
-- "run" means the file is a program, and opening it runs it (Lua files).
-- /etc/filetypes.cfg can add to or change this: { lua = "viewer", nfp = "paint" }
K.fileTypes = {
    txt = "viewer", md = "viewer", log = "viewer", cfg = "viewer", lua = "run",
    json = "viewer", csv = "viewer", ini = "viewer", nfp = "paint",
}

local function fileType(path)
    local ext = path:match("%.([%w_]+)$")
    ext = ext and ext:lower()
    local custom = privileged(function()
        if not orig.fs.exists("/etc/filetypes.cfg") then return nil end
        local f = orig.fs.open("/etc/filetypes.cfg", "r")
        local t = textutils.unserialize(f.readAll() or "")
        f.close()
        return type(t) == "table" and t or nil
    end)
    local app = (custom and ext and custom[ext]) or (ext and K.fileTypes[ext]) or "viewer"
    if app ~= "run" and not K.apps[app] then app = "viewer" end
    return app
end

-- Shortcuts are small files ending in .lnk: { name = "...", target = "/path" } or { app = "id" }.
function K.readShortcut(path)
    local f = fs.open(path, "r") -- as the calling program, so it can only read what it's allowed to
    if not f then return nil end
    local data = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(data) ~= "table" then return nil end
    if type(data.target) ~= "string" and type(data.app) ~= "string" then return nil end
    return data
end

-- Open a file or folder with the right app. how = "edit" opens files in the Editor,
-- how = "view" in the Text Viewer (to read a program's code rather than run it).
function K.openFile(path, how, depth)
    if type(path) ~= "string" then return nil, "No file given" end
    path = "/" .. combine(path, "")
    if not fs.exists(path) then return nil, "There's no " .. path end
    if fs.isDir(path) then return K.launchApp("files", { path, n = 1 }) end
    if path:match("%.lnk$") and how ~= "edit" then
        local link = K.readShortcut(path)
        if not link then return nil, "That shortcut is broken" end
        if link.app then return K.launchApp(link.app) end
        if (depth or 0) > 4 then return nil, "Too many shortcuts in a row" end
        return K.openFile(link.target, nil, (depth or 0) + 1)
    end
    if how == "edit" then return K.launchApp("editor", { path, n = 1 }) end
    if how == "view" then return K.launchApp("viewer", { path, n = 1 }) end
    local app = fileType(path)
    if app == "run" then
        -- an installed app's own program (from its folder, or its folder on a
        -- floppy): open it as that app, with its window, keys and arguments
        local abs = combine(path, "")
        local id = abs:match("^opt/([^/]+)/main%.lua$") or abs:match("^[^/]+/phoenix%-apps/([^/]+)/main%.lua$")
        if id and K.apps[id] then return K.launchApp(id) end
        local name = path:match("([^/]+)$")
        return K.spawn({ path = path, name = name, args = { n = 0 }, hold = true, window = { title = name, w = 53, h = 21, exact = true } })
    end
    return K.launchApp(app, { path, n = 1 })
end

------------------------------------------------------------------ per-user settings
local function settingsPath(user) return "/usr/" .. user .. "/.config/phoenix.cfg" end

function K.loadSettings(user)
    return privileged(function()
        local path = settingsPath(user)
        if orig.fs.exists(path) then
            local f = orig.fs.open(path, "r")
            local data = textutils.unserialize(f.readAll() or "")
            f.close()
            if type(data) == "table" then return data end
        end
        return {}
    end)
end

function K.getSetting(key, default)
    local s = K.session
    local v = s and s.settings[key]
    if v == nil then return default end
    return v
end

-- The system volume as a multiplier: 0 (muted) to 1 (full).
function K.masterVolume()
    if K.getSetting("sound.muted", false) then return 0 end
    local v = tonumber(K.getSetting("sound.volume", 100)) or 100
    -- on a curve, like any volume control: ears hear loudness in proportions, so
    -- 50% on the slider should sound about half as loud, not nearly as loud as 100%
    local share = math.max(0, math.min(100, v)) / 100
    return share * share
end

function K.setSetting(key, value)
    local s = K.session
    if not s then return end
    s.settings[key] = value
    privileged(function()
        local f = orig.fs.open(settingsPath(s.name), "w")
        if f then f.write(textutils.serialize(s.settings)) f.close() end
    end)
    if key == "display.big" then sys.wm.resize() else sys.desktop.refresh() end
end

-- The installed build (the start of the hash in /system/manifest.txt), or nil.
function K.build()
    return privileged(function()
        local f = orig.fs.open("/system/manifest.txt", "r")
        if not f then return nil end
        local text = f.readAll() or ""
        f.close()
        local b = text:match("#%s*build%s*=%s*(%S+)")
        return b and b:sub(1, 7)
    end)
end

------------------------------------------------------------------ the API programs see as `phoenix`
function K.hostname()
    return orig.os.getComputerLabel() or ("computer-" .. orig.os.getComputerID())
end

------------------------------------------------------------------ file share
-- Sending files between nearby Phoenix computers over a modem (wireless, ender or
-- wired). It uses its own channel, not rednet, so it works whatever else is running.
-- The sender offers, the person at the other computer accepts or declines, and the
-- files land in their Downloads folder.
local SHARE_CH = 39271
K.SHARE_MAX = 200 * 1024 -- bytes in one go
K.share = { listeners = {}, out = {}, incoming = nil }

-- Every modem on this computer (wireless, ender and wired), each listening on the
-- share channel, so computers on a cable network and over the air can all be reached.
local function shareModems()
    local list = {}
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "modem" then
            local m = peripheral.wrap(side)
            if m then
                pcall(m.open, SHARE_CH)
                list[#list + 1] = m
            end
        end
    end
    return list
end
local function shareModem() return shareModems()[1] end
K.shareModem = shareModem

local function shareSend(msg)
    local list = shareModems()
    if #list == 0 then return false end
    msg.phx, msg.from = "share", orig.os.getComputerID()
    for _, m in ipairs(list) do pcall(m.transmit, SHARE_CH, SHARE_CH, msg) end
    return true
end

local function myName() return orig.os.getComputerLabel() or ("Computer " .. orig.os.getComputerID()) end

local function sizeText(n)
    if n < 1024 then return n .. " bytes" end
    return ("%d KB"):format(math.ceil(n / 1024))
end

-- Someone is signed in and hasn't switched receiving off (Settings > Sharing).
function K.shareReceiving()
    local s = K.session
    return s ~= nil and not s.guest and K.getSetting("share.receive", true) ~= false
end

-- Tell a program that's sharing what happened: os.pullEvent() gets
-- "phoenix_share", what, ...
local function shareTell(pid, ...)
    local p = K.procs[pid]
    if not p then K.share.listeners[pid] = nil return end
    K.resume(p, "phoenix_share", ...)
end

-- A safe name for a received file: no folders climbing out, no characters CC refuses.
local function cleanPath(rel)
    local parts = {}
    for part in tostring(rel):gmatch("[^/\\]+") do
        part = part:gsub("[%c\"%*:<>%?|]", "")
        if part ~= "" and part ~= "." and part ~= ".." then parts[#parts + 1] = part:sub(1, 64) end
    end
    return #parts > 0 and parts or { "file" }
end

-- "notes.txt", then "notes (2).txt" and so on if Downloads already has one.
local function freeName(dir, name)
    if not orig.fs.exists(dir .. "/" .. name) then return name end
    local base, ext = name:match("^(.-)(%.[^%.]*)$")
    if not base or base == "" then base, ext = name, "" end
    local n = 2
    while orig.fs.exists(dir .. "/" .. base .. " (" .. n .. ")" .. ext) do n = n + 1 end
    return base .. " (" .. n .. ")" .. ext
end

local function shareOffer(msg)
    -- the same offer can arrive twice when both computers share two networks
    K.share.seen = K.share.seen or {}
    if msg.xfer == nil or K.share.seen[msg.xfer] then return end
    -- (only the recent ones are remembered, so it can't grow forever)
    K.share.seenCount = (K.share.seenCount or 0) + 1
    if K.share.seenCount > 200 then K.share.seen, K.share.seenCount = {}, 1 end
    K.share.seen[msg.xfer] = true
    local function no(why) shareSend({ t = "answer", to = msg.from, xfer = msg.xfer, ok = false, why = why }) end
    if not K.shareReceiving() then return no("isn't accepting files") end
    if K.share.incoming then return no("is busy with another transfer") end
    local files = msg.files
    if type(files) ~= "table" or #files == 0 or #files > 100 then return no("couldn't read the request") end
    -- every file has to be described properly before anything's set up: a bad one
    -- from another computer mustn't leave this one stuck "busy" for good
    for _, f in ipairs(files) do
        if type(f) ~= "table" or type(f.name) ~= "string" or f.name == "" or #f.name > 200 then
            return no("couldn't read the request")
        end
    end
    local total = tonumber(msg.total) or 0
    if total > K.SHARE_MAX then return no("only takes up to " .. sizeText(K.SHARE_MAX) .. " at once") end
    if total + 8192 > orig.fs.getFreeSpace("/") then return no("doesn't have enough space") end
    local s = K.session
    local inc = { from = msg.from, xfer = msg.xfer, files = files, total = total, session = s, got = 0, bytes = 0,
        name = tostring(msg.name or ("Computer " .. msg.from)):sub(1, 32), tops = {} }
    K.share.incoming = inc
    local what = #files == 1 and tostring(files[1].name):match("([^/]+)$") or (#files .. " files")
    inc.what = what
    local function answer(ok)
        if K.share.incoming ~= inc or inc.answered then return end
        inc.answered = true
        if not ok then
            K.share.incoming = nil
            K.log("INFO", "Declined " .. what .. " from " .. inc.name)
            return no("declined")
        end
        inc.dir = "/usr/" .. s.name .. "/downloads"
        privileged(function() if not orig.fs.isDir(inc.dir) then orig.fs.makeDir(inc.dir) end end)
        shareSend({ t = "answer", to = inc.from, xfer = inc.xfer, ok = true })
        -- give up if the files stop arriving
        K.after(60, function()
            if K.share.incoming == inc then
                K.share.incoming = nil
                sys.wm.notify({ title = "Transfer failed", text = what .. " from " .. inc.name .. " didn't arrive.", buttons = { { "OK" } } })
            end
        end)
    end
    sys.wm.notify({
        title = "Incoming files",
        text = inc.name .. " wants to send you " .. what .. " (" .. sizeText(total) .. ").",
        buttons = { { "Accept", function() answer(true) end }, { "Decline", function() answer(false) end } },
    })
    K.after(60, function() if not inc.answered then answer(false) end end)
end

local function shareFile(msg)
    local inc = K.share.incoming
    if not inc or not inc.dir or msg.xfer ~= inc.xfer or msg.from ~= inc.from then return end
    local i = tonumber(msg.i)
    local f = i and inc.files[i]
    if not f or type(msg.data) ~= "string" or inc.done and inc.done[i] then return end
    if K.session ~= inc.session then K.share.incoming = nil return end
    inc.bytes = inc.bytes + #msg.data
    if inc.bytes > inc.total + 1024 then -- more than was offered: stop
        K.share.incoming = nil
        shareSend({ t = "got", to = inc.from, xfer = inc.xfer, ok = false, why = "was sent more than it agreed to" })
        return
    end
    -- the first folder or file name of each item gets its own free name, the rest follows it
    local parts = cleanPath(f.name)
    local top = parts[1]
    if not inc.tops[top] then
        local free
        privileged(function() free = freeName(inc.dir, top) end)
        inc.tops[top] = free
    end
    parts[1] = inc.tops[top]
    local path = inc.dir .. "/" .. table.concat(parts, "/")
    local ok = privileged(function()
        local parent = path:match("^(.*)/[^/]+$")
        if parent and not orig.fs.isDir(parent) then orig.fs.makeDir(parent) end
        local h = orig.fs.open(path, "wb")
        if not h then return false end
        h.write(msg.data)
        h.close()
        return true
    end)
    K.fsChanged = true
    inc.done = inc.done or {}
    inc.done[i] = true
    inc.got = inc.got + 1
    if not ok then inc.failed = true end
    if inc.got < #inc.files then return end
    K.share.incoming = nil
    shareSend({ t = "got", to = inc.from, xfer = inc.xfer, ok = not inc.failed, why = inc.failed and "couldn't save everything" or nil })
    K.log("INFO", "Received " .. inc.what .. " from " .. inc.name .. " into " .. inc.dir)
    local dir = inc.dir
    sys.wm.notify({
        title = inc.failed and "Some files didn't save" or "Files received",
        text = inc.what .. " from " .. inc.name .. (inc.failed and " only partly saved" or " is in Downloads") .. ".",
        buttons = { { "Open Downloads", function() K.launchApp("files", { dir, n = 1 }) end }, { "OK" } },
    })
end

function K.shareMessage(msg, distance)
    local me = orig.os.getComputerID()
    if msg.from == me or (msg.to ~= nil and msg.to ~= me) then return end
    local t = msg.t
    if t == "hello" then
        shareSend({ t = "here", to = msg.from, name = myName(), accepting = K.shareReceiving() })
    elseif t == "here" then
        for pid in pairs(K.share.listeners) do
            shareTell(pid, "found", msg.from, tostring(msg.name):sub(1, 32), msg.accepting == true, distance)
        end
    elseif t == "offer" then
        shareOffer(msg)
    elseif t == "file" then
        shareFile(msg)
    elseif t == "answer" then
        local o = K.share.out[msg.xfer]
        if not o or o.to ~= msg.from then return end
        if not msg.ok then
            K.share.out[msg.xfer] = nil
            shareTell(o.pid, "answer", msg.xfer, false, tostring(msg.why or "declined"))
            return
        end
        if o.sending then return end -- the same answer again, over another network
        o.sending = true
        shareTell(o.pid, "answer", msg.xfer, true)
        for i, f in ipairs(o.files) do shareSend({ t = "file", to = o.to, xfer = msg.xfer, i = i, data = f.data }) end
    elseif t == "got" then
        local o = K.share.out[msg.xfer]
        if not o or o.to ~= msg.from then return end
        K.share.out[msg.xfer] = nil
        shareTell(o.pid, "done", msg.xfer, msg.ok == true, msg.why and tostring(msg.why))
    end
end

local DEVNAMES = "/etc/devices.cfg" -- device names (see K.deviceNames)

function K.makeApi(p)
    -- apiVersion goes up whenever programs get something new to use, so an app can
    -- check before using it: 1 = Phoenix OS 1.0.0, 2 = 1.0.1 (display.identify,
    -- display.forAll, system.updateFiles, apiVersion itself)
    local A = { version = sys.version, edition = sys.edition, dev = sys.dev == true, apiVersion = 2 }
    local function isAdmin() return p.admin or p.system end

    function A.user() return p.user, p.admin end
    function A.pid() return p.pid end
    function A.hostname() return K.hostname() end

    A.window = {
        setTitle = function(title)
            if p.win and type(title) == "string" then sys.wm.setTitle(p.win, title) end
        end,
        getTitle = function() return p.win and p.win.title end,
        -- files dragged out of this window and let go at (x, y) of it: if that's over
        -- another Files window of the same person, it gets them (a phoenix_drop event)
        dropFiles = function(paths, x, y)
            if not p.win or type(paths) ~= "table" or type(x) ~= "number" or type(y) ~= "number" then return false end
            local target, tx, ty = sys.wm.dropTarget(p.win, x, y)
            -- onto the desktop: into the person's Desktop folder (copied from another drive)
            if target == "desktop" then
                local folder = "/usr/" .. p.user .. "/desktop"
                if not orig.fs.isDir(folder) then return false end
                local moved = 0
                for _, from in ipairs(paths) do
                    if type(from) == "string" and fs.exists(from) then
                        local to = folder .. "/" .. fs.getName(from)
                        if combine(fs.getDir(from), "") ~= combine(folder, "") and not fs.exists(to) then
                            local ok = pcall(fs.getDrive(from) == fs.getDrive(folder) and fs.move or fs.copy, from, to)
                            if ok then moved = moved + 1 end
                        end
                    end
                end
                if moved > 0 then sys.desktop.refresh() end
                return moved > 0
            end
            local q = target and target.proc
            if not q or q.app ~= "files" or q.user ~= p.user or q.status ~= "alive" then return false end
            local list = {}
            for _, path in ipairs(paths) do if type(path) == "string" then list[#list + 1] = path end end
            local data = textutils.serialize(list)
            K.after(0, function() K.resume(q, "phoenix_drop", data, tx, ty) end)
            sys.wm.focusWindow(target)
            return true
        end,
        setSize = function(w, h)
            if p.win and type(w) == "number" and type(h) == "number" then sys.wm.setSize(p.win, w, h) end
        end,
        close = function()
            K.kill(p)
            error("Terminated", 0)
        end,
    }

    A.proc = {
        list = function()
            local out = {}
            for _, q in ipairs(K.list()) do
                out[#out + 1] = {
                    pid = q.pid, name = q.name, user = q.user, cpu = q.cpu, system = q.system,
                    window = q.win and q.win.title or nil, started = q.started, app = q.app,
                    appName = q.app and K.apps and K.apps[q.app] and K.apps[q.app].name or nil,
                }
            end
            return out
        end,
        -- Running totals in milliseconds, for working out how busy the computer is.
        stats = function() return { busy = K.busy, programs = K.procCpu, now = epoch("utc") } end,
        kill = function(pid)
            local q = K.procs[pid]
            if not q then return false, "No such process" end
            if not isAdmin() and q.user ~= p.user then return false, "Access denied" end
            -- Phoenix's own (security boxes, the desktop...) only by Phoenix
            if q.system and not p.system then return false, "Access denied" end
            K.kill(q)
            if q == p then error("Terminated", 0) end
            return true
        end,
    }

    -- Installed apps: { { id = , name = }, ... }
    function A.apps()
        local out = {}
        for _, app in ipairs(K.appOrder) do out[#out + 1] = { id = app.id, name = app.name, hidden = app.hidden == true } end
        return out
    end
    function A.launch(id, ...)
        if type(id) ~= "string" then return nil, "No such app" end
        return K.launchApp(id, tpack(...))
    end
    -- Open a file, folder or shortcut with the right app; how = "edit" opens it for editing.
    function A.open(path, how) return K.openFile(path, how) end
    function A.readShortcut(path)
        if type(path) ~= "string" then return nil end
        return K.readShortcut(path)
    end
    -- Ask the desktop to redraw (after adding or removing a shortcut on it).
    function A.refreshDesktop() sys.desktop.refresh() end
    -- The built-in wallpapers: { { id, name }, ... }
    function A.wallpapers()
        local out = {}
        for _, wp in ipairs(sys.wallpaper.list) do out[#out + 1] = { id = wp.id, name = wp.name } end
        return out
    end
    -- Look for added or removed programs in /apps and /opt again.
    function A.installUpdate(info, progress) return K.installUpdate(p, info, progress) end
    -- Monitors: what's attached and how each is used. Changing it needs an administrator.
    A.display = {
        get = function()
            local out, cfg = {}, K.displayConfig()
            for _, side in ipairs(peripheral.getNames()) do
                if peripheral.getType(side) == "monitor" then
                    local m = sys.wm.mons[side]
                    local c = cfg[side] or {}
                    out[#out + 1] = {
                        side = side, colour = peripheral.call(side, "isColour"),
                        mode = (c.mode == "mirror" or c.mode == "extend") and c.mode or "off", pos = c.pos or "right",
                        w = m and m.w, h = m and m.h, copyOf = m and m.copyOf,
                    }
                end
            end
            table.sort(out, function(a, b) return a.side < b.side end)
            return out
        end,
        set = function(side, c)
            -- an administrator can let everyone set up the monitors
            if not isAdmin() and K.systemConfig().displayForAll ~= true then return false, "Administrator rights needed" end
            if type(side) ~= "string" or type(c) ~= "table" then return false, "Bad settings" end
            local mode = c.mode
            if mode ~= "off" and mode ~= "mirror" and mode ~= "extend" then return false, "Bad mode" end
            K.setDisplay(side, { mode = mode, pos = c.pos == "left" and "left" or "right" })
            K.log("INFO", p.user .. " set the " .. side .. " monitor to " .. mode)
            return true
        end,
        -- every monitor shows its name for 10 seconds (time to go and look)
        identify = function() sys.wm.identify(10) return true end,
        -- can standard users change what the monitors do? (administrators decide)
        forAll = function() return K.systemConfig().displayForAll == true end,
        setForAll = function(on)
            if not isAdmin() then return false, "Administrator rights needed" end
            local cfg = K.systemConfig()
            cfg.displayForAll = on and true or nil
            privileged(function()
                local f = orig.fs.open("/etc/system.cfg", "w")
                f.write(textutils.serialize(cfg))
                f.close()
            end)
            K.log("INFO", p.user .. (on and " let everyone change the monitors" or " made the monitors administrators-only"))
            return true
        end,
    }
    -- Device names: what Phoenix calls a peripheral. name(n) is what to show (the
    -- given name, or the real one); rename needs an administrator.
    A.devices = {
        name = function(n) return type(n) == "string" and (K.deviceName(n) or n) or n end,
        nickname = function(n) return K.deviceName(n) end,
        rename = function(n, new)
            if not isAdmin() then return false, "Administrator rights needed" end
            if type(n) ~= "string" then return false, "Bad device" end
            if new ~= nil and type(new) ~= "string" then return false, "Bad name" end
            new = new and new:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 24) or ""
            local all = K.deviceNames()
            all[n] = new ~= "" and new or nil
            privileged(function()
                local f = orig.fs.open(DEVNAMES, "w")
                f.write(textutils.serialize(all))
                f.close()
            end)
            K.log("INFO", p.user .. (new ~= "" and (" named " .. n .. " \"" .. new .. "\"") or (" cleared the name of " .. n)))
            sys.desktop.refresh()
            return true
        end,
    }
    -- File share: send files to nearby Phoenix computers (see K.shareMessage).
    A.share = {
        status = function()
            return { modem = shareModem() ~= nil, receiving = K.getSetting("share.receive", true) ~= false,
                name = myName(), max = K.SHARE_MAX }
        end,
        setReceiving = function(on)
            if not (K.session and K.session.name == p.user) then return false end
            K.setSetting("share.receive", on and true or false)
            return true
        end,
        -- Ask who's nearby; answers come as "phoenix_share", "found", id, name, accepting.
        find = function()
            if not shareModem() then return false, "There's no modem attached. Put a wireless modem on this computer." end
            K.share.listeners[p.pid] = true
            shareSend({ t = "hello" })
            return true
        end,
        -- Offer files or folders to computer `to`. Returns a transfer id, then
        -- "phoenix_share", "answer", id, ok, why and "phoenix_share", "done", id, ok, why.
        send = function(to, paths)
            if type(to) ~= "number" or type(paths) ~= "table" then return nil, "Bad request" end
            if not shareModem() then return nil, "There's no modem attached." end
            local files, total = {}, 0
            local function add(path, rel)
                if #files > 100 or total > K.SHARE_MAX then return end
                if not can(p, path, false) then error(denied(path), 0) end
                if orig.fs.isDir(path) then
                    for _, name in ipairs(orig.fs.list(path)) do add(combine(path, name), rel .. "/" .. name) end
                elseif orig.fs.exists(path) then
                    local h = orig.fs.open(path, "rb")
                    local data = h and h.readAll() or ""
                    if h then h.close() end
                    files[#files + 1] = { name = rel, data = data }
                    total = total + #data
                end
            end
            local ok, err = pcall(function()
                for _, path in ipairs(paths) do
                    if type(path) == "string" then add(combine(path, ""), (combine(path, ""):match("([^/]+)$") or "file")) end
                end
            end)
            if not ok then return nil, err end
            if #files == 0 then return nil, "There's nothing to send (empty folders don't count)." end
            if #files > 100 then return nil, "That's too many files: 100 at most." end
            if total > K.SHARE_MAX then return nil, "That's too big: " .. sizeText(K.SHARE_MAX) .. " at most in one go." end
            local xfer = tostring(epoch("utc")) .. "-" .. math.random(1000, 9999)
            local list = {}
            for i, f in ipairs(files) do list[i] = { name = f.name, size = #f.data } end
            K.share.out[xfer] = { pid = p.pid, to = to, files = files }
            K.share.listeners[p.pid] = true
            shareSend({ t = "offer", to = to, xfer = xfer, name = myName(), files = list, total = total })
            K.log("INFO", p.user .. " offered " .. #files .. " file(s) to computer " .. to)
            return xfer
        end,
        cancel = function(xfer) K.share.out[xfer] = nil end,
        stop = function() K.share.listeners[p.pid] = nil end,
    }
    -- Settings > Updates > Check: look for app updates too, straight away.
    function A.checkApps()
        if not isAdmin() or not K.session then return false end
        local s = K.session
        K.spawn({ name = "App update check", system = true, fn = function()
            local okS, errS = pcall(K.checkStoreUpdates, s, true)
            if not okS then K.log("WARN", "App update check failed: " .. tostring(errS)) end
        end })
        return true
    end
    -- The last background update check: { at = epoch ms, text = "Up to date" } or nil.
    function A.updateStatus()
        local c = K.lastCheck
        return c and { at = c.at, text = c.text }
    end
    -- Ask for administrator rights (an admin signs it off). True if this program has them now.
    function A.elevate(reason) return K.elevate(p, reason) end
    function A.isAdmin() return p.admin == true or p.system == true end
    -- The event log (/etc/events.log), for Event Viewer: administrators only.
    function A.events()
        if not isAdmin() then return nil, "Administrator rights needed" end
        return privileged(function()
            local f = orig.fs.exists(LOG) and orig.fs.open(LOG, "r")
            if not f then return "" end
            local text = f.readAll() or ""
            f.close()
            return text
        end)
    end
    function A.clearEvents()
        if not isAdmin() then return false, "Administrator rights needed" end
        privileged(function() if orig.fs.exists(LOG) then orig.fs.delete(LOG) end end)
        K.log("INFO", p.user .. " cleared the event log")
        return true
    end
    -- What's new: the release notes, /system/whatsnew.txt (anyone can read them).
    -- the lock on Phoenix's own files (guardWrite): open until restart, or close again
    A.seal = {
        get = function() return not K.coreOpen end,
        set = function(on, password)
            if on then K.coreOpen = false K.log("INFO", p.user .. " locked Phoenix OS files again") return true end
            if not isAdmin() then return false, "Administrator rights needed" end
            local who = p.elevatedBy or p.user
            local u = privileged(sys.users.verify, who, tostring(password or ""))
            if not (u and u.admin) then
                K.log("WARN", "Wrong password unlocking Phoenix OS files, by " .. p.user)
                return false, "That isn't " .. who .. "'s password"
            end
            K.coreOpen = true
            K.log("WARN", p.user .. " unlocked Phoenix OS files until restart")
            return true
        end,
    }
    -- Now playing, for the sound panel by the clock: a music app (Phoenix Music) says
    -- what's on; the panel's buttons send it "phoenix_media" events: "toggle", "next", "prev".
    A.media = {
        set = function(info)
            if type(info) ~= "table" or type(info.title) ~= "string" then return false end
            K.media = { pid = p.pid, title = info.title:sub(1, 80), playing = info.playing == true,
                artist = type(info.artist) == "string" and info.artist:sub(1, 60) or nil }
            sys.wm.dirty = true
            return true
        end,
        clear = function()
            if K.media and K.media.pid == p.pid then K.media = nil sys.wm.dirty = true end
        end,
    }
    A.printing = {
        printers = function() return K.printers() end,
        submit = function(job) return K.submitPrint(p, job) end,
        jobs = function() return K.printJobs() end,
        cancel = function(id) return K.cancelPrint(p, id) end,
    }
    function A.whatsnew()
        return privileged(function()
            local f = orig.fs.open("/system/whatsnew.txt", "r")
            if not f then return nil end
            local text = f.readAll()
            f.close()
            return text
        end)
    end
    -- Phoenix Software licences: text, version (anyone can read them). The Phoenix OS
    -- licence, or with "app" and an app's name, the licence for Phoenix Software's
    -- Store apps with that name filled in.
    function A.eula(kind, appName)
        local file = kind == "app" and "/system/eula-apps.txt" or "/system/eula.txt"
        return privileged(function()
            local f = orig.fs.open(file, "r")
            if not f then return nil end
            local text = f.readAll() or ""
            f.close()
            local v = text:match("^#%s*version%s*=%s*(%S+)") or "1"
            text = text:gsub("^#[^\n]*\n", "")
            if kind == "app" then
                local name = type(appName) == "string" and appName ~= "" and appName or "this app"
                text = text:gsub("{app}", (name:gsub("%%", "%%%%")))
            end
            return text, v
        end)
    end

    -- Get a "phoenix_fs" event whenever a file or folder changes (Files uses this to
    -- keep every open window up to date).
    function A.watchFiles() K.fsWatchers[p.pid] = true end

    function A.rescanApps()
        K.scanApps()
        sys.desktop.refresh()
    end
    -- Run any program in a new window.
    function A.run(path, ...)
        if type(path) ~= "string" then return nil, "No program given" end
        local name = combine(path, ""):match("([^/]+)$") or path
        return K.spawn({ path = path, name = name, args = tpack(...), hold = true, window = { title = name, w = 53, h = 21, exact = true } })
    end

    -- Phoenix's own apps (Settings, Shell...) shut down when asked; anything else has
    -- to ask whoever's using the computer first, like os.shutdown().
    local function ownApp()
        if p.system then return true end
        local function ours(path)
            path = combine(tostring(path or ""), "")
            return path:sub(1, 5) == "apps/" or path:sub(1, 7) == "system/" or path:sub(1, 4) == "rom/"
        end
        if not ours(p.path) then return false end
        -- a script run inside Phoenix's Shell is the script, not the Shell
        local prog = p.shellCtl and p.shellCtl.running and p.shellCtl.running()
        if type(prog) == "string" and combine(prog, "") ~= combine(p.path or "", "") and not ours(prog) then return false end
        return true
    end
    local function powerFor(action)
        return function()
            if not ownApp() and not K.askPower(p, action) then return false end
            K.power(action)
            return true
        end
    end
    A.power = {
        shutdown = powerFor("shutdown"),
        reboot = powerFor("reboot"),
        logoff = powerFor("logoff"),
        lock = function() K.power("lock") end,
        -- delete every account, setting and Store app (and /usr unless keepFiles),
        -- then restart into first-run setup. Administrators only, and the administrator's
        -- password again (whoever signed off this program, if it was elevated), so a
        -- computer left signed in can't be wiped by whoever walks up to it.
        wipe = function(password, keepFiles, remove)
            if not isAdmin() then return false, "Administrator rights needed" end
            local who = p.elevatedBy or p.user
            local u = privileged(sys.users.verify, who, tostring(password or ""))
            if not (u and u.admin) then
                K.log("WARN", "Wrong password for a wipe by " .. p.user)
                return false, "That isn't " .. who .. "'s password"
            end
            K.log("WARN", p.user .. (remove and " removed Phoenix OS" or " wiped Phoenix OS") .. (keepFiles and " (files kept)" or ""))
            K.wipeKeep, K.wipeRemove = keepFiles == true, remove == true
            K.power("wipe")
            return true
        end,
    }

    A.users = {
        list = function() return privileged(sys.users.list) end,
        exists = function(name) return privileged(sys.users.exists, name) end,
        add = function(name, password, admin)
            if not isAdmin() then return false, "Administrator rights needed" end
            local ok, err = privileged(sys.users.add, name, password, admin)
            if ok then K.log("INFO", p.user .. " created user " .. name) end
            return ok, err
        end,
        remove = function(name)
            if not isAdmin() then return false, "Administrator rights needed" end
            if K.session and K.session.name == name then return false, "That user is signed in" end
            local ok, err = privileged(sys.users.remove, name)
            if ok then K.log("INFO", p.user .. " removed user " .. name) end
            return ok, err
        end,
        -- Anyone can change their own password with the old one ("" if they have none);
        -- administrators can set anyone's. "" as the new password means no password.
        setPassword = function(name, new, old)
            if name ~= p.user and not isAdmin() then return false, "Administrator rights needed" end
            if name == p.user and not privileged(sys.users.verify, name, old) then
                local wait = privileged(sys.users.lockedFor, name)
                return false, wait and ("Too many tries. Wait " .. wait .. "s and try again") or "Current password is wrong"
            end
            local ok, err = privileged(sys.users.setPassword, name, new)
            if ok then K.log("INFO", p.user .. " changed the password for " .. name) end
            return ok, err
        end,
        -- Administrators: clear someone's password so they pick a new one at their next sign-in.
        resetPassword = function(name, temp)
            if not isAdmin() then return false, "Administrator rights needed" end
            if name == p.user then return false, "Use Password to change your own" end
            local ok, err = privileged(sys.users.resetPassword, name, temp)
            if ok then K.log("WARN", p.user .. " reset the password for " .. name) end
            return ok, err
        end,
    }

    A.settings = {
        get = function(key, default)
            if K.session and K.session.name == p.user then return K.getSetting(key, default) end
            return default
        end,
        set = function(key, value)
            if type(key) ~= "string" then return false end
            local tv = type(value)
            if tv ~= "string" and tv ~= "number" and tv ~= "boolean" and tv ~= "nil" then return false end
            if K.session and K.session.name == p.user then K.setSetting(key, value) return true end
            return false
        end,
    }

    A.system = {
        info = function()
            local w, h = native.getSize()
            return {
                version = sys.version, edition = sys.edition, id = orig.os.getComputerID(),
                label = orig.os.getComputerLabel(), host = _HOST, width = w, height = h,
                uptime = orig.os.clock(), free = orig.fs.getFreeSpace("/"), capacity = orig.fs.getCapacity("/"),
                booted = K.booted, build = K.build(),
            }
        end,
        -- what's installed and where updates come from, for people who can't read
        -- /system and /etc themselves (the Updates page for standard users and guests)
        updateFiles = function()
            return privileged(function()
                local function read(path)
                    local f = orig.fs.exists(path) and orig.fs.open(path, "r")
                    if not f then return nil end
                    local t = f.readAll()
                    f.close()
                    return t
                end
                return { manifest = read("/system/manifest.txt"), config = read("/etc/update.cfg") }
            end)
        end,
        setLabel = function(label)
            if not isAdmin() then return false, "Administrator rights needed" end
            if label ~= nil and type(label) ~= "string" then return false, "Bad label" end
            orig.os.setComputerLabel(label)
            return true
        end,
        -- Recovery at start-up (F8 into CraftOS), kept in /etc/system.cfg for boot.lua.
        recovery = function() return K.systemConfig().recovery ~= false end,
        setRecovery = function(on)
            if not isAdmin() then return false, "Administrator rights needed" end
            local cfg = K.systemConfig()
            cfg.recovery = on and true or false
            privileged(function()
                local f = orig.fs.open("/etc/system.cfg", "w")
                f.write(textutils.serialize(cfg))
                f.close()
            end)
            K.log("WARN", "Recovery at start-up turned " .. (on and "on" or "off") .. " by " .. p.user)
            return true
        end,
    }
    return A
end

------------------------------------------------------------------ sessions and power
function K.power(action) K.pending = action end

------------------------------------------------------------------ guest
-- The guest account: no password, standard rights, and a fresh empty home each
-- time; everything in /usr/guest is deleted when guest signs out. Switched on in
-- Settings > Users (/etc/login.cfg: guest = true).
function K.loginConfig()
    return privileged(function()
        if not orig.fs.exists("/etc/login.cfg") then return {} end
        local f = orig.fs.open("/etc/login.cfg", "r")
        local cfg = textutils.unserialize(f.readAll() or "")
        f.close()
        return type(cfg) == "table" and cfg or {}
    end)
end

function K.systemConfig()
    return privileged(function()
        if not orig.fs.exists("/etc/system.cfg") then return {} end
        local f = orig.fs.open("/etc/system.cfg", "r")
        local cfg = textutils.unserialize(f.readAll() or "")
        f.close()
        return type(cfg) == "table" and cfg or {}
    end)
end

function K.guestEnabled() return K.loginConfig().guest == true end

function K.wipeGuest()
    privileged(function()
        if orig.fs.exists("/usr/guest") then orig.fs.delete("/usr/guest") end
    end)
end

function K.startGuest()
    if not K.guestEnabled() then return false end
    K.wipeGuest()
    privileged(function()
        orig.fs.makeDir("/usr/guest")
        orig.fs.makeDir("/usr/guest/documents")
    end)
    K.startSession({ name = "guest", admin = false, guest = true })
    sys.wm.alert("Guest account", "You're signed in as a guest. Anything you save or change is deleted when you sign out, so the next person starts fresh. Guests can't install apps or change system settings.")
    return true
end

------------------------------------------------------------------ printing
-- The print queue. Apps lay out their pages (lib/print.lua) and hand them over; the
-- kernel prints them a page at a time, so a job carries on after its app has closed.
-- When a printer runs out of paper or ink, or its tray is full, the job waits and
-- its owner gets told once; it carries on by itself once that's sorted.
-- A job: { id, user, title, printer, pages = { { "line", ... }, ... }, copies,
--          done = pages printed so far, status = "Waiting" / "Printing" / a problem }
K.printQueue = {}
local nextJob = 1
local PAGE_W, PAGE_H = 25, 21

-- The sound panel's play/pause, next and previous buttons
function K.mediaControl(action)
    if K.media and K.procs[K.media.pid] then orig.os.queueEvent("phoenix_media", action) end
end

------------------------------------------------------------------ device names
-- Names people give their devices ("Office printer" for printer_3), kept in
-- /etc/devices.cfg. Only what Phoenix shows changes; programs still use the real name.
function K.deviceNames()
    return privileged(function()
        if not orig.fs.exists(DEVNAMES) then return {} end
        local f = orig.fs.open(DEVNAMES, "r")
        local t = textutils.unserialize(f.readAll() or "")
        f.close()
        return type(t) == "table" and t or {}
    end)
end
function K.deviceName(name)
    local n = K.deviceNames()[name]
    return type(n) == "string" and n ~= "" and n or nil
end

function K.printers()
    local out = {}
    local rp = realG.peripheral
    for _, name in ipairs(rp.getNames()) do
        if rp.getType(name) == "printer" then
            local paper, ink = 0, 0
            pcall(function() paper = rp.call(name, "getPaperLevel") or 0 end)
            pcall(function() ink = rp.call(name, "getInkLevel") or 0 end)
            out[#out + 1] = { name = name, paper = paper, ink = ink,
                label = K.deviceName(name) or (name:match("^printer_(%d+)$") and ("Printer " .. name:match("%d+"))) or ("Printer (" .. name .. ")") }
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

local function printerLabel(name)
    for _, pr in ipairs(K.printers()) do if pr.name == name then return pr.label end end
    return name
end

local function tellOwner(job, title, text)
    if K.session and K.session.name == job.user and sys.wm then
        sys.wm.notify({ title = title, text = text, buttons = { { "Print queue", function() K.launchApp("printq") end }, { "OK" } } })
    end
end

-- Set a job's status; its owner hears about a problem once (not every retry).
local function setStatus(job, status, problem)
    if job.status == status then return end
    job.status = status
    if problem then tellOwner(job, "Printing paused", status .. ": " .. printerLabel(job.printer) .. " is waiting to print " .. job.title .. ".") end
    if sys.desktop then sys.desktop.refreshTray() end
end

local pumping = false
local function pump()
    pumping = false
    local job = K.printQueue[1]
    if not job then return end
    local rp = realG.peripheral
    local again = 0.4
    if rp.getType(job.printer) ~= "printer" then
        setStatus(job, "Printer not connected", true)
        again = 2
    else
        local function call(m, ...) return rp.call(job.printer, m, ...) end
        local total = #job.pages * job.copies
        if job.open then
            -- a page that's been printed but couldn't come out (the tray was full)
            if call("endPage") then job.open = false job.done = job.done + 1
            else setStatus(job, "Output tray full", true) again = 2 end
        elseif call("newPage") then
            local n = job.done % #job.pages + 1
            local lines = job.pages[n]
            local copy = math.floor(job.done / #job.pages) + 1
            call("setPageTitle", job.title .. (#job.pages > 1 and (" " .. n .. "/" .. #job.pages) or ""))
            for i = 1, math.min(#lines, PAGE_H) do
                call("setCursorPos", 1, i)
                call("write", lines[i]:sub(1, PAGE_W))
            end
            setStatus(job, "Printing " .. (job.done + 1) .. " of " .. total .. (job.copies > 1 and (" (copy " .. copy .. ")") or ""))
            if call("endPage") then job.done = job.done + 1
            else job.open = true setStatus(job, "Output tray full", true) again = 2 end
        else
            local paper, ink = call("getPaperLevel") or 0, call("getInkLevel") or 0
            setStatus(job, paper == 0 and "Out of paper" or ink == 0 and "Out of ink" or "Output tray full", true)
            again = 2
        end
        if job.done >= total then
            table.remove(K.printQueue, 1)
            K.log("INFO", job.user .. " printed " .. job.title .. " (" .. total .. " pages) on " .. job.printer)
            if K.session and K.session.name == job.user and sys.wm then
                sys.wm.notify({ title = "Printed", text = job.title .. ": " .. total .. (total == 1 and " page" or " pages") .. " on " .. printerLabel(job.printer) .. "." , buttons = { { "OK" } } })
            end
            if sys.desktop then sys.desktop.refreshTray() end
            again = 0.2
        end
    end
    if #K.printQueue > 0 then
        pumping = true
        K.after(again, pump)
    end
end

function K.submitPrint(p, job)
    if type(job) ~= "table" or type(job.pages) ~= "table" or #job.pages == 0 then return nil, "Nothing to print" end
    if type(job.printer) ~= "string" or realG.peripheral.getType(job.printer) ~= "printer" then return nil, "That printer isn't connected" end
    local pages = {}
    for i, pg in ipairs(job.pages) do
        if i > 500 then break end
        local lines = {}
        if type(pg) == "table" then
            for j = 1, math.min(#pg, PAGE_H) do lines[j] = tostring(pg[j]):sub(1, PAGE_W) end
        end
        pages[#pages + 1] = lines
    end
    local entry = {
        id = nextJob, user = p.user, printer = job.printer, pages = pages, done = 0, status = "Waiting",
        title = (type(job.title) == "string" and job.title ~= "") and job.title:sub(1, 40) or "Document",
        copies = math.max(1, math.min(99, math.floor(tonumber(job.copies) or 1))),
    }
    nextJob = nextJob + 1
    K.printQueue[#K.printQueue + 1] = entry
    if sys.desktop then sys.desktop.refreshTray() end
    if not pumping then pumping = true K.after(0.1, pump) end
    return entry.id
end

function K.printJobs()
    local out = {}
    for _, j in ipairs(K.printQueue) do
        out[#out + 1] = { id = j.id, user = j.user, title = j.title, printer = j.printer, printerLabel = printerLabel(j.printer),
            status = j.status, done = j.done, total = #j.pages * j.copies }
    end
    return out
end

-- Anyone can cancel their own jobs; administrators can cancel anyone's.
function K.cancelPrint(p, id)
    for i, j in ipairs(K.printQueue) do
        if j.id == id then
            if j.user ~= p.user and not (p.admin or p.system) then return false, "That's someone else's" end
            table.remove(K.printQueue, i)
            if j.open then pcall(realG.peripheral.call, j.printer, "endPage") end
            K.log("INFO", p.user .. " cancelled printing " .. j.title)
            if sys.desktop then sys.desktop.refreshTray() end
            return true
        end
    end
    return false, "That job has finished"
end

------------------------------------------------------------------ what's new
-- After an update, each user sees /system/whatsnew.txt once. Its "# id =" line
-- changes when there's something new to say; small fixes keep the same id.
local function whatsNewId()
    return privileged(function()
        if not orig.fs.exists("/system/whatsnew.txt") then return nil end
        local f = orig.fs.open("/system/whatsnew.txt", "r")
        local text = f.readAll() or ""
        f.close()
        return text:match("#%s*id%s*=%s*(%S+)")
    end)
end

function K.startSession(user)
    local fresh = not user.guest and not privileged(orig.fs.exists, settingsPath(user.name)) -- a brand-new account
    K.session = { name = user.name, admin = user.admin, guest = user.guest, started = epoch("utc"), settings = K.loadSettings(user.name) }
    -- CraftOS settings: the computer's own, then this user's on top
    if realG.settings then
        privileged(function()
            realG.settings.clear()
            if orig.fs.exists("/.settings") then realG.settings.load("/.settings") end
            local mine = "/usr/" .. user.name .. "/.config/settings"
            if orig.fs.exists(mine) then realG.settings.load(mine) end
        end)
    end
    K.log("INFO", user.name .. " signed in")
    -- accounts made before Desktop, Documents and Downloads were made for everyone
    privileged(function()
        for _, d in ipairs({ "desktop", "documents", "downloads" }) do
            local path = "/usr/" .. user.name .. "/" .. d
            if not user.guest and orig.fs.isDir("/usr/" .. user.name) and not orig.fs.exists(path) then orig.fs.makeDir(path) end
        end
    end)
    sys.wm.overlay = nil
    sys.desktop.start()
    sys.wm.invalidate()
    if user.admin then
        K.after(5, K.checkForUpdate)
        K.after(40, K.checkForUpdate) -- again shortly after: GitHub can still be serving the old list for a few minutes after a push
        K.scheduleUpdateChecks(K.session)
    end
    -- Sticky Notes come back (not for guests: theirs are wiped)
    if not user.guest and K.apps.notes then
        local hasNotes = privileged(function()
            local dir = "/usr/" .. user.name .. "/.notes"
            return orig.fs.isDir(dir) and #orig.fs.list(dir) > 0
        end)
        local sess = K.session
        if hasNotes then K.after(0.5, function() if K.session == sess then K.launchApp("notes", { "::restore", n = 1 }) end end) end
    end
    -- announcements from Phoenix Software, for everyone signed in
    K.after(8, K.checkAnnouncement)
    K.scheduleAnnouncements(K.session)
    do
        local s = K.session
        K.after(10, function() if K.session == s then K.checkSpace(s) end end)
        K.scheduleSpaceChecks(s)
    end
    -- What's new: shown once per user after an update (not to guests or brand-new accounts)
    local id = whatsNewId()
    local seen = K.getSetting("whatsnew.seen")
    if id and not user.guest and seen ~= id then
        K.setSetting("whatsnew.seen", id)
        -- show the notes for every version since the one they last saw
        if not fresh and K.apps.whatsnew then
            K.after(1, function() K.launchApp("whatsnew", { type(seen) == "string" and seen or id, n = 1 }) end)
        end
    end
end

-- Look for an update in the background and, if there is one, offer it in a notification.
-- Runs 5 seconds after an administrator signs in, then every 2 minutes while they stay
-- signed in, so a new version pushed mid-session still shows up. Each new build is only
-- offered once per session (pressing Later means later, not in 10 minutes).
-- Fails silently: no internet, GitHub down or http switched off just means no notification.
local UPDATE_EVERY = 120 -- seconds between background update checks

-- Something went into (or came out of) a disk drive: offer to open or play it.
function K.diskEvent(name, side)
    local WM = sys.wm
    if name == "disk_eject" then
        if WM.toast and WM.toast.diskSide == side then WM.toast.close() end
        return
    end
    if not K.session or WM.overlay or type(side) ~= "string" then return end
    local toast
    if disk.hasAudio(side) then
        toast = WM.notify({
            title = "Music disc inserted",
            text = (disk.getAudioTitle(side) or "A music disc") .. " (" .. side .. " drive)",
            buttons = { { "Play", function() disk.playAudio(side) end }, { "Ignore" } },
        })
    elseif disk.hasData(side) then
        local mount = disk.getMountPath(side)
        toast = WM.notify({
            title = "Disk inserted",
            text = (disk.getLabel(side) or "A floppy disk") .. " (" .. side .. " drive)",
            buttons = { { "Open", function() K.launchApp("files", { "/" .. mount, n = 1 }) end }, { "Ignore" } },
        })
    end
    if toast then toast.diskSide = side end
end

-- Announcements: a message from Phoenix Software to every computer ("Merry Christmas!").
-- It's /announcement.txt in the Phoenix OS repo, on the branch this computer updates
-- from (main for everyone; development builds on dev can be sent test messages):
--   # id = xmas-2026          change it for each new message
--   # title = Merry Christmas!
--   # until = 2026-12-27      optional: not shown after this date
--   # editions = all          optional: all, or e.g. "standard, enterprise"
--   The message itself, on the lines after.
-- Each user sees each message once. It's only ever shown as text, never run.
local ANNOUNCE_BASE = "https://raw.githubusercontent.com/MADDXSTUDIOS/Phoenix-OS/"
local ANNOUNCE_EVERY = 300

function K.parseAnnouncement(text)
    if type(text) ~= "string" then return nil end
    local a, body = {}, {}
    for line in (text:sub(1, 4000) .. "\n"):gmatch("(.-)\r?\n") do
        local k, v = line:match("^#%s*(%w+)%s*=%s*(.-)%s*$")
        if k then a[k:lower()] = v
        elseif not line:match("^#") then body[#body + 1] = line end
    end
    -- plain text only: no control characters, sensible lengths
    local function clean(s, max) return (tostring(s or ""):gsub("[%c]", ""):sub(1, max)) end
    for i, l in ipairs(body) do body[i] = clean(l, 200) end
    a.text = table.concat(body, "\n"):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 600)
    a.id = clean(a.id, 40)
    a.title = clean(a.title ~= "" and a.title or "Phoenix OS", 30)
    if a.id == "" or a.text == "" then return nil end
    return a
end

function K.checkAnnouncement()
    local s = K.session
    if not s or s.checkingAnnouncement or sys.wm.overlay then return end
    s.checkingAnnouncement = true
    K.spawn({
        name = "Announcements", system = true,
        fn = function()
            local text
            local okU, update = pcall(K.loadUpdater)
            local branch = okU and update.getBranch() or "main"
            -- (a fresh copy: GitHub otherwise hands out a cached one for a few minutes)
            local res = http and http.get(ANNOUNCE_BASE .. branch .. "/announcement.txt?cb=" .. epoch("utc"))
            if res then
                text = res.readAll()
                res.close()
            end
            s.checkingAnnouncement = false
            local a = K.parseAnnouncement(text)
            if not a or K.session ~= s or sys.wm.overlay then return end
            if K.getSetting("announce.seen") == a.id then return end
            if a["until"] and a["until"]:match("^%d%d%d%d%-%d%d%-%d%d$") and os.date("!%Y-%m-%d") > a["until"] then return end
            if a.editions and a.editions ~= "" and a.editions:lower() ~= "all"
                and not (", " .. a.editions:lower() .. ","):find("[%s,]" .. sys.edition:lower() .. "%s*,") then
                return
            end
            K.setSetting("announce.seen", a.id)
            K.log("INFO", "Showed announcement " .. a.id .. " to " .. s.name)
            sys.wm.alert(a.title, a.text, 12)
        end,
    })
end

-- Low disk space: a warning (once, until there's room again) when less than a tenth
-- of the disk is free, checked shortly after signing in and then every minute.
function K.checkSpace(s)
    local free = orig.fs.getFreeSpace("/")
    local cap = orig.fs.getCapacity and orig.fs.getCapacity("/") or 1000000
    local low = free < cap * 0.1
    if low and not s.warnedSpace then
        s.warnedSpace = true
        sys.wm.notify({
            title = "Running out of space",
            text = ("Only %d KB left on this computer. Saving files and installing apps may start to fail."):format(math.floor(free / 1024)),
            buttons = { { "Storage", function() K.launchApp("settings", { "storage", n = 1 }) end }, { "Later" } },
        })
    elseif not low then
        s.warnedSpace = nil
    end
end
function K.scheduleSpaceChecks(s)
    K.after(60, function()
        if K.session ~= s then return end
        K.checkSpace(s)
        K.scheduleSpaceChecks(s)
    end)
end

function K.scheduleAnnouncements(s)
    K.after(ANNOUNCE_EVERY, function()
        if K.session ~= s then return end
        K.checkAnnouncement()
        K.scheduleAnnouncements(s)
    end)
end

-- The system's own copy of the updater. It needs to see `sys`: that's how it knows
-- this is a development build (so it follows the dev branch, not main) and how it
-- checks downloads (sys.sha256).
function K.loadUpdater()
    local fn = assert(loadfile("/lib/update.lua", nil, setmetatable({ sys = sys }, { __index = realG })))
    return fn()
end

-- "0.3.10" is newer than "0.3.9": compare the numbers one by one.
local function newerVersion(a, b)
    local x, y = {}, {}
    for n in tostring(a):gmatch("%d+") do x[#x + 1] = tonumber(n) end
    for n in tostring(b):gmatch("%d+") do y[#y + 1] = tonumber(n) end
    for i = 1, math.max(#x, #y) do
        local p, q = x[i] or 0, y[i] or 0
        if p ~= q then return p > q end
    end
    return false
end

-- The quick check reads GitHub's cached copy of the file list, which can be a few
-- minutes behind: right after updating, it can still show the version you just
-- replaced. So before offering an update, look it up exactly (one request to
-- GitHub's API). If that can't be done, only offer a newer version number.
function K.confirmUpdate(update, quick)
    local ok, exact = pcall(update.check, nil, false)
    if ok and exact and exact.commit then return exact end
    local mine = quick.current and quick.current.version
    if mine and not newerVersion(quick.version, mine) then quick.available = false end
    return quick
end

function K.checkForUpdate()
    local s = K.session
    if not s or not s.admin then return end
    if K.getSetting("update.auto", true) == false then
        K.lastCheck = { at = epoch("utc"), text = "Automatic checks are off" }
        return
    end
    if sys.wm.overlay then return end -- locked: try again next time, so it isn't missed
    if K.checking then return end -- the last one is still waiting on the internet
    K.checking = true
    K.spawn({
        name = "Update check", system = true,
        fn = function()
            local text, found
            local ok, update = pcall(K.loadUpdater)
            if not ok then
                text = "The updater is missing"
            else
                local ok2, info, err = pcall(update.check, nil, true)
                if ok2 and info and info.available then info = K.confirmUpdate(update, info) end
                if not ok2 then text = "Check failed: " .. tostring(info)
                elseif not info then text = tostring(err)
                elseif not info.available then text = "Up to date"
                else
                    text = update.describe(info) .. " is available"
                    found = info
                end
            end
            K.checking = false
            if K.session == s then
                local okS, errS = pcall(K.checkStoreUpdates, s)
                if not okS then K.log("WARN", "App update check failed: " .. tostring(errS)) end
            end
            -- remember how it went (Settings > Updates shows it); failures go in the event log
            local prev = K.lastCheck and K.lastCheck.text
            K.lastCheck = { at = epoch("utc"), text = text }
            if text ~= prev and not found and text ~= "Up to date" then K.log("WARN", "Update check: " .. text) end
            if not found or K.session ~= s then return end
            if s.offeredBuild == found.build then return end
            s.offeredBuild = found.build
            K.log("INFO", "Update check: offered " .. text)
            sys.wm.notify({
                title = "Update available",
                text = "Phoenix OS " .. update.describe(found) .. " is ready to install.",
                buttons = {
                    { "Update", function() K.launchApp("settings", { "update", n = 1 }) end },
                    { "Later" },
                },
            })
        end,
    })
end

-- Ember Store apps with a newer version in the store. Only checks; the Store does
-- the updating. Each set of updates is offered once a session.
local STORE_LIST = "https://raw.githubusercontent.com/MADDXSTUDIOS/EmberStorePhoenixOS/main/apps.cfg"
local function fetch(url)
    if not http then return nil end
    local ok, res = pcall(http.get, url .. "?cb=" .. epoch("utc"))
    if not ok or not res then return nil end
    local body = res.readAll()
    res.close()
    return body
end

function K.storeUpdates()
    local installed = {} -- [store id] = installed version
    privileged(function()
        for _, dir in ipairs(orig.fs.isDir("/opt") and orig.fs.list("/opt") or {}) do
            local path = "/opt/" .. dir .. "/app.cfg"
            if orig.fs.exists(path) then
                local f = orig.fs.open(path, "r")
                local cfg = textutils.unserialize(f.readAll() or "")
                f.close()
                if type(cfg) == "table" and cfg.store then installed[cfg.store] = tostring(cfg.version or "0") end
            end
        end
    end)
    if not next(installed) then return {} end
    local body = fetch(STORE_LIST)
    local list = body and textutils.unserialize(body:gsub("^%-%-[^\n]*", ""):gsub("\n%-%-[^\n]*", "\n"))
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, app in ipairs(list) do
        local have = type(app) == "table" and installed[app.id]
        if have then
            local v = app.version
            if app.versionUrl then
                local b = fetch(app.versionUrl)
                v = b and b:match("^%s*v?([%w%.%-]+)") or v
            end
            if v and newerVersion(tostring(v), have) then out[#out + 1] = { id = app.id, name = app.name or app.id, version = v } end
        end
    end
    return out
end

function K.checkStoreUpdates(s, again)
    local found = K.storeUpdates()
    if found == nil then K.log("WARN", "App update check: couldn't read the Ember Store list") return end
    if again then s.offeredApps = nil end -- asked for by hand: offer again even after Later
    if not found or #found == 0 or K.session ~= s then return end
    local key = {}
    for _, a in ipairs(found) do key[#key + 1] = a.id .. "@" .. a.version end
    key = table.concat(key, ",")
    if s.offeredApps == key then return end
    s.offeredApps = key
    local names = found[1].name
    if #found == 2 then names = names .. " and " .. found[2].name
    elseif #found > 2 then names = names .. " and " .. (#found - 1) .. " other apps" end
    K.log("INFO", "Store update check: " .. key)
    sys.wm.notify({
        title = "App updates available",
        text = names .. (#found == 1 and " has an update" or " have updates") .. " in the Ember Store.",
        buttons = {
            { "Update all", function() K.launchApp("store", { "update-all", n = 1 }) end },
            { "Later" },
        },
    })
end

-- Keep checking every couple of minutes for as long as this session lasts.
function K.scheduleUpdateChecks(s)
    K.after(UPDATE_EVERY, function()
        if K.session ~= s then return end
        K.checkForUpdate()
        K.scheduleUpdateChecks(s)
    end)
end

function K.endSession()
    for _, p in ipairs(K.list()) do K.kill(p) end
    K.modalBusy, K.modalOwner = false, nil
    if K.session then K.log("INFO", K.session.name .. " signed out") end
    local wasGuest = K.session and K.session.guest
    sys.desktop.stop()
    sys.wm.toast = nil
    K.session = nil
    sys.wm.log, sys.wm.unread = {}, 0
    K.coreOpen = false -- Phoenix OS files lock again for the next person
    if wasGuest then K.wipeGuest() end
end

-- A kernel timer: fn runs in the kernel after t seconds.
function K.after(t, fn)
    local id = orig.os.startTimer(t)
    K.timers[id] = fn
    return id
end

local function doPending()
    local action = K.pending
    K.pending = nil
    if action == "lock" then
        if K.session then sys.login.lock() end
    elseif action == "logoff" then
        K.endSession()
        sys.login.show()
    elseif action == "shutdown" or action == "reboot" then
        K.endSession()
        K.log("INFO", action == "reboot" and "Restarting" or "Shutting down")
        sys.wm.splash(action == "reboot" and "Restarting..." or "Shutting down...")
        pcall(sys.wm.blankMonitors)
        K.unpatch()
        if action == "reboot" then orig.os.reboot() else orig.os.shutdown() end
    elseif action == "wipe" then
        K.endSession()
        sys.wm.splash(K.wipeRemove and "Removing Phoenix OS..." or "Wiping...")
        privileged(function()
            -- same as recovery's wipe (/system/wipe.lua): the update branch is kept
            local updateCfg
            if not K.wipeRemove and orig.fs.exists("/etc/update.cfg") then
                local f = orig.fs.open("/etc/update.cfg", "r")
                updateCfg = f.readAll()
                f.close()
            end
            local paths = { "/etc", "/opt", "/tmp" }
            if K.wipeRemove then
                for _, p in ipairs({ "/system", "/lib", "/apps", "/startup.lua" }) do paths[#paths + 1] = p end
                settings.unset("shell.allow_disk_startup")
                pcall(settings.save, "/.settings")
            end
            for _, path in ipairs(paths) do
                if orig.fs.exists(path) then orig.fs.delete(path) end
            end
            if not K.wipeKeep and orig.fs.exists("/usr") then orig.fs.delete("/usr") end
            if updateCfg then
                orig.fs.makeDir("/etc")
                local f = orig.fs.open("/etc/update.cfg", "w")
                f.write(updateCfg)
                f.close()
            end
        end)
        pcall(sys.wm.blankMonitors)
        K.unpatch()
        orig.os.reboot()
    end
end

------------------------------------------------------------------ events
local inputEvents = {
    key = true, key_up = true, char = true, paste = true, terminate = true,
    mouse_click = true, mouse_up = true, mouse_drag = true, mouse_scroll = true,
}

local function dispatch(ev)
    local name = ev[1]
    if inputEvents[name] then
        sys.wm.input(tunpack(ev, 1, ev.n))
    elseif name == "timer" then
        local owner = K.timers[ev[2]]
        if owner then
            K.timers[ev[2]] = nil
            if type(owner) == "function" then
                owner(ev[2])
            else
                owner.timers[ev[2]] = nil
                K.resume(owner, "timer", ev[2])
            end
        end
    elseif name == "alarm" then
        for _, p in ipairs(K.list()) do
            if p.alarms[ev[2]] then
                p.alarms[ev[2]] = nil
                K.resume(p, "alarm", ev[2])
            end
        end
    elseif name == "phoenix_event" then
        local p = K.procs[ev[2]]
        if p then K.resume(p, tunpack(ev, 3, ev.n)) end
    elseif name == "disk" or name == "disk_eject" then
        K.diskEvent(name, ev[2])
        for _, p in ipairs(K.list()) do K.resume(p, tunpack(ev, 1, ev.n)) end
    elseif name == "monitor_touch" and sys.wm.mons[ev[2]] then
        sys.wm.monitorTouch(ev[2], ev[3], ev[4])
    elseif name == "monitor_resize" and sys.wm.mons[ev[2]] then
        pcall(sys.wm.monitorResized, ev[2])
    elseif name == "peripheral" or name == "peripheral_detach" then
        sys.desktop.refreshTray()
        pcall(sys.wm.setupMonitors)
        pcall(shareModem)
        for _, p in ipairs(K.list()) do K.resume(p, tunpack(ev, 1, ev.n)) end
    elseif name == "modem_message" and ev[3] == SHARE_CH and type(ev[5]) == "table" and ev[5].phx == "share" then
        -- file share: Phoenix's own, not passed to programs
        local ok, err = pcall(K.shareMessage, ev[5], ev[6])
        if not ok then K.log("ERROR", "File share: " .. tostring(err)) end
    elseif name == "term_resize" then
        sys.wm.resize()
    elseif name == "http_success" or name == "http_failure" or name == "http_check"
        or name == "websocket_success" or name == "websocket_failure" then
        local list = (name == "http_check" and K.httpChecking) or (name:sub(1, 9) == "websocket" and K.wsWaiting) or K.httpWaiting
        local p = asked(list, ev[2])
        if p then
            if name == "websocket_success" then K.wsOwners[ev[2]] = p.pid end
            K.resume(p, tunpack(ev, 1, ev.n))
        else
            -- nobody on record (asked before Phoenix was watching): as before, to everyone
            for _, q in ipairs(K.list()) do K.resume(q, tunpack(ev, 1, ev.n)) end
        end
    elseif (name == "websocket_message" or name == "websocket_closed") and K.wsOwners[ev[2]] then
        local p = K.procs[K.wsOwners[ev[2]]]
        if name == "websocket_closed" then K.wsOwners[ev[2]] = nil end
        if p then K.resume(p, tunpack(ev, 1, ev.n)) end
    else
        -- Everything else (network, peripherals, redstone, http...) goes to every program.
        for _, p in ipairs(K.list()) do K.resume(p, tunpack(ev, 1, ev.n)) end
    end
end

function K.main()
    K.booted = epoch("utc")
    -- Standard folders. /tmp is emptied on every start.
    if fs.exists("/tmp") then fs.delete("/tmp") end
    for _, d in ipairs({ "/tmp", "/etc", "/usr", "/opt", "/apps", "/lib" }) do
        if not fs.exists(d) then fs.makeDir(d) end
    end
    K.patch()
    K.scanApps()
    sys.wm.init()
    pcall(sys.wm.setupMonitors)
    pcall(shareModem)
    K.log("INFO", "Phoenix OS " .. sys.version .. " started on computer " .. orig.os.getComputerID())
    sys.login.show()
    sys.wm.flush()
    while true do
        local ev = tpack(cyield())
        local t0 = epoch("utc")
        dispatch(ev)
        while K.pending do doPending() end
        -- something was written, moved or deleted: tell the programs that asked (Files)
        if K.fsChanged then
            K.fsChanged = false
            for pid in pairs(K.fsWatchers) do
                local p = K.procs[pid]
                if p then K.resume(p, "phoenix_fs") else K.fsWatchers[pid] = nil end
            end
            if sys.desktop.checkFolder then pcall(sys.desktop.checkFolder) end
        end
        sys.wm.flush()
        K.busy = K.busy + (epoch("utc") - t0) -- for Task Manager: Phoenix's own share is busy minus programs
    end
end

return K
