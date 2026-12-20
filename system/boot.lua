-- Phoenix OS boot: check the computer, load the system and start the kernel.
local VERSION = "1.0.1-dev"
-- Development builds (version ending in -dev) get extras that release builds leave out:
-- switching update branch, and touch-screen help for testing in the CraftOS-PC phone app.
local DEV = VERSION:find("%-dev$") ~= nil
local TOUCH = DEV and mobile ~= nil
local EDITION = "Standard"
local MIN_W, MIN_H = 51, 19

local native = term.native()
local w, h = native.getSize()

-- Phoenix OS needs an advanced computer. Anything else gets a plain message and CraftOS.
if not native.isColour() or turtle or pocket or w < MIN_W or h < MIN_H then
    term.clear()
    term.setCursorPos(1, 1)
    print("Phoenix OS " .. VERSION)
    print()
    print("This computer is not compatible with Phoenix OS.")
    print()
    print("Phoenix OS needs an Advanced Computer with a")
    print("colour screen of at least " .. MIN_W .. "x" .. MIN_H .. " characters.")
    print()
    print("A command-line edition for standard computers")
    print("is planned.")
    return
end

-- Phoenix's own files are packed to save space (lib/pack.lua). From here on, opening
-- one gives its normal text, so everything (loadfile, require, Editor, Shell, even
-- CraftOS in recovery) reads them as usual, and copying one out gives a normal file.
if fs.exists("/lib/pack.lua") then
    local okP, pack = pcall(dofile, "/lib/pack.lua")
    if okP and type(pack) == "table" then
        local MAGIC = pack.MAGIC
        local rawOpen, rawCopy, rawMove, combine = fs.open, fs.copy, fs.move, fs.combine
        -- the normal text of a packed file, or nil if it isn't one
        local function unpacked(path)
            if type(path) ~= "string" or not (pack.readable or pack.packable)(combine(path, "")) then return nil end
            local f = rawOpen(path, "rb")
            if not f then return nil end
            local head = f.read(#MAGIC)
            if head ~= MAGIC then f.close() return nil end
            local rest = f.readAll() or ""
            f.close()
            local okU, text = pcall(pack.unpack, MAGIC .. rest)
            return okU and text or nil
        end
        -- a read-only handle over some text, behaving like CC's own
        local function handle(text, binary)
            local pos, closed, n = 1, false, #text
            local hd = {}
            local function check() if closed then error("attempt to use a closed file", 3) end end
            function hd.read(count)
                check()
                if count == nil and binary then
                    if pos > n then return nil end
                    pos = pos + 1
                    return text:byte(pos - 1)
                end
                count = count or 1
                if count == 0 then return pos <= n and "" or nil end
                if pos > n then return nil end
                local s = text:sub(pos, pos + count - 1)
                pos = pos + #s
                return s
            end
            function hd.readLine(withTrailing)
                check()
                if pos > n then return nil end
                local e = text:find("\n", pos, true)
                local line = text:sub(pos, e or n)
                pos = (e or n) + 1
                if not withTrailing then line = line:gsub("\r?\n$", "") end
                return line
            end
            function hd.readAll()
                check()
                local s = text:sub(pos)
                pos = n + 1
                return s
            end
            function hd.seek(whence, offset)
                check()
                offset = offset or 0
                local base = (whence == "set" and 0) or (whence == "end" and n) or (pos - 1)
                local to = base + offset
                if to < 0 then return nil, "Position is negative" end
                pos = to + 1
                return to
            end
            function hd.close() check() closed = true end
            return hd
        end
        fs.open = function(path, mode)
            if mode == "r" or mode == "rb" then
                local text = unpacked(path)
                if text then return handle(text, mode == "rb") end
            end
            return rawOpen(path, mode)
        end
        -- after copying or moving out of Phoenix's folders, turn packed files back into text
        local function plainAll(path)
            if fs.isDir(path) then
                for _, name in ipairs(fs.list(path)) do plainAll(combine(path, name)) end
                return
            end
            local f = rawOpen(path, "rb")
            if not f then return end
            local head = f.read(#MAGIC)
            local rest = head == MAGIC and f.readAll() or nil
            f.close()
            if rest then
                local okU, text = pcall(pack.unpack, MAGIC .. rest)
                if okU then
                    local o = rawOpen(path, "wb")
                    if o then o.write(text) o.close() end
                end
            end
        end
        local function fromPhoenix(path)
            local p = combine(tostring(path), "")
            return p:match("^system/") or p:match("^lib/") or p:match("^apps/") or p:match("^opt/")
                or p == "system" or p == "lib" or p == "apps" or p == "opt"
        end
        fs.copy = function(from, to)
            rawCopy(from, to)
            if fromPhoenix(from) and not fromPhoenix(to) then plainAll(to) end
        end
        fs.move = function(from, to)
            rawMove(from, to)
            if fromPhoenix(from) and not fromPhoenix(to) then plainAll(to) end
        end
    end
end

local function readConfig()
    local cfg = { recovery = true }
    -- (a damaged or odd settings file, even a folder in its place, just means the
    -- defaults: it must never stop Phoenix starting)
    pcall(function()
        if fs.exists("/etc/system.cfg") and not fs.isDir("/etc/system.cfg") then
            local f = fs.open("/etc/system.cfg", "r")
            if not f then return end
            local data = textutils.unserialize(f.readAll() or "")
            f.close()
            if type(data) == "table" then
                for k, v in pairs(data) do cfg[k] = v end
                cfg.recovery = data.recovery ~= false -- only a real "false" turns it off
            end
        end
    end)
    return cfg
end
local config = readConfig()

-- CraftOS runs a floppy's startup file instead of the computer's own when a disk is
-- in a drive, which would skip Phoenix (and its sign-in) completely. Turn that off.
if settings.get("shell.allow_disk_startup") ~= false then
    settings.set("shell.allow_disk_startup", false)
    pcall(settings.save, "/.settings")
end

-- Recovery gives full access to the computer, so an administrator has to sign in
-- first (unless there are no accounts yet, or the account file can't be read, which
-- is when recovery is needed most). Uses the same lockout as the sign-in screen.
local function adminCheck()
    local ok, users = pcall(function()
        local env = setmetatable({}, { __index = _G })
        env.sys = { sha256 = assert(loadfile("/lib/sha256.lua", nil, env))() }
        return assert(loadfile("/system/users.lua", nil, env))()
    end)
    if not ok or type(users) ~= "table" or users.count() == 0 then return true end
    term.setTextColour(colors.white)
    print("Phoenix OS recovery")
    term.setTextColour(colors.lightGray)
    print("An administrator has to sign in to use recovery.")
    print("Pressed F8 by mistake? Leave the name empty and")
    print("press Enter to carry on into Phoenix OS.")
    term.setTextColour(colors.white)
    if TOUCH and mobile.openKeyboard then pcall(mobile.openKeyboard, true) end
    -- Ctrl+T mustn't be a way round this: read with terminate ignored
    local pull = os.pullEvent
    os.pullEvent = os.pullEventRaw
    local allowed = false
    for _ = 1, 3 do
        write("Administrator: ")
        local name = (read() or ""):lower():gsub("%s", "")
        if name == "" then break end -- carry on into Phoenix
        write("Password: ")
        local pass = read("\7") or ""
        local u = users.verify(name, pass)
        if u and u.admin then allowed = true break end
        local wait = users.lockedFor(name)
        term.setTextColour(colors.red)
        print(wait and ("Too many tries. Wait " .. wait .. "s.") or "That isn't an administrator's name and password.")
        term.setTextColour(colors.white)
    end
    os.pullEvent = pull
    return allowed
end

local function centre(y, text, colour)
    native.setTextColour(colour)
    native.setCursorPos(math.floor((w - #text) / 2) + 1, y)
    native.write(text)
end

-- Recovery: plain CraftOS, with a `repair` command that downloads Phoenix OS again.
local function recoveryShell()
    print("Phoenix OS recovery: you are in CraftOS.")
    print()
    term.setTextColour(colors.yellow)
    print("  repair   download Phoenix OS again")
    print("           (keeps accounts, settings and files)")
    term.setTextColour(colors.red)
    print("  wipe     delete every account, setting and app")
    print("           (start again from setup)")
    term.setTextColour(colors.white)
    print("  reboot   start Phoenix OS again")
    print()
    term.setTextColour(colors.lightGray)
    print("Editing files in /system, /lib or /apps can break")
    print("Phoenix OS, and updates may undo your changes.")
    term.setTextColour(colors.white)
    if shell and fs.exists("/system/repair.lua") then shell.setAlias("repair", "/system/repair.lua") end
    if shell and fs.exists("/system/wipe.lua") then shell.setAlias("wipe", "/system/wipe.lua") end
end

local function resetScreen()
    for i = 0, 15 do native.setPaletteColour(2 ^ i, term.nativePaletteColour(2 ^ i)) end
    term.setBackgroundColour(colors.black)
    term.setTextColour(colors.white)
    term.setCursorBlink(false)
    term.clear()
    term.setCursorPos(1, 1)
end

-- Start-up screen. Pressing F8 here leaves for CraftOS (while recovery is switched on).
native.setBackgroundColour(colors.black)
native.clear()
native.setCursorBlink(false)
centre(math.floor(h / 2) - 1, "P H O E N I X   O S", colors.orange)
centre(math.floor(h / 2) + 1, "Starting...", colors.lightGray)
if config.recovery then
    -- F8, or a tap on the screen for touch screens with no keyboard (a bit longer to tap on those)
    centre(h, TOUCH and "Tap here for recovery" or "Press F8 for recovery", colors.gray)
    local timer = os.startTimer(TOUCH and 2 or 0.8)
    while true do
        local ev, a, _, y = os.pullEventRaw()
        if ev == "timer" and a == timer then break end
        if (ev == "key" and a == keys.f8) or (TOUCH and ev == "mouse_click" and y == h) then
            resetScreen()
            if not adminCheck() then
                print()
                print("Starting Phoenix OS instead...")
                local t = os.startTimer(1.5) -- not sleep(): Ctrl+T there would drop to CraftOS
                repeat local e2, id = os.pullEventRaw() until e2 == "timer" and id == t
                break
            end
            resetScreen()
            recoveryShell()
            -- no keyboard on a touch screen otherwise: bring it up
            if TOUCH and mobile.openKeyboard then pcall(mobile.openKeyboard, true) end
            return
        end
    end
end

local sys = { version = VERSION, edition = EDITION, native = native, config = config, dev = DEV, touch = TOUCH }
local kenv = setmetatable({ sys = sys }, { __index = _G })

-- A thin bar under "Starting..." fills as each part of Phoenix loads (and unpacks).
local MODULES, loaded = 10, 0
local BAR_W = math.min(24, w - 4)
local barX, barY = math.floor((w - BAR_W) / 2) + 1, math.floor(h / 2) + 3
local function step()
    loaded = loaded + 1
    local fill = math.floor(BAR_W * math.min(1, loaded / MODULES))
    native.setCursorPos(barX, barY)
    native.setBackgroundColour(colors.orange)
    native.write((" "):rep(fill))
    native.setBackgroundColour(colors.gray)
    native.write((" "):rep(BAR_W - fill))
    native.setBackgroundColour(colors.black)
end

local function module(path)
    local fn, err = loadfile(path, nil, kenv)
    if not fn then error(err, 0) end
    local r = fn()
    pcall(step)
    return r
end

local ok, err = xpcall(function()
    sys.theme = module("/system/theme.lua")
    sys.wallpaper = module("/system/wallpaper.lua")
    sys.sha256 = module("/lib/sha256.lua")
    sys.ui = module("/lib/ui.lua")
    sys.users = module("/system/users.lua")
    sys.shelllib = module("/system/shelllib.lua")
    sys.kernel = module("/system/kernel.lua")
    sys.wm = module("/system/wm.lua")
    sys.desktop = module("/system/desktop.lua")
    sys.login = module("/system/login.lua")
    sys.kernel.main()
end, function(e) return tostring(e) .. "\n" .. debug.traceback() end)

-- Only reached if the system itself failed. Put CraftOS back and say what happened.
if sys.kernel then pcall(sys.kernel.unpatch) end
term.redirect(native)
resetScreen()
pcall(function()
    fs.makeDir("/etc")
    local f = fs.open("/etc/crash.log", "a")
    f.write(os.date("%Y-%m-%d %H:%M:%S") .. " Phoenix OS " .. VERSION .. "\n" .. tostring(err) .. "\n\n")
    f.close()
end)
term.setTextColour(colors.red)
print("Phoenix OS has stopped")
term.setTextColour(colors.white)
print()
print(tostring(err))
print()
term.setTextColour(colors.lightGray)
print("Saved to /etc/crash.log")
print("R = restart" .. (config.recovery and "    C = CraftOS" or ""))
-- the same as buttons, for touch screens (development builds)
local by = -1
if TOUCH then
    print()
    local _
    _, by = term.getCursorPos()
    term.setBackgroundColour(colors.orange)
    term.setTextColour(colors.white)
    term.write(" Restart ")
    term.setBackgroundColour(colors.black)
    term.write("  ")
    if config.recovery then
        term.setBackgroundColour(colors.gray)
        term.write(" CraftOS ")
    end
    term.setBackgroundColour(colors.black)
    term.setTextColour(colors.white)
end
while true do
    local ev, a, x, y = os.pullEventRaw()
    local tapped = ev == "mouse_click" and y == by
    if (ev == "key" and a == keys.r) or (tapped and x <= 9) then os.reboot() end
    if config.recovery and ((ev == "key" and a == keys.c) or (tapped and x >= 12 and x <= 20)) then
        term.clear()
        term.setCursorPos(1, 1)
        if not adminCheck() then os.reboot() end
        term.clear()
        term.setCursorPos(1, 1)
        recoveryShell()
        if TOUCH and mobile.openKeyboard then pcall(mobile.openKeyboard, true) end
        return
    end
end
