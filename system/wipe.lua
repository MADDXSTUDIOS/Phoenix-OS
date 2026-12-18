-- Phoenix OS wipe, for recovery mode (type `wipe` in CraftOS). Two choices:
--  * start again: every account, setting and Ember Store app is deleted, and Phoenix
--    OS starts again from first-run setup;
--  * remove Phoenix OS completely: the computer goes back to plain CraftOS.
-- Either way, everyone's files (/usr) go too, unless you choose to keep them.
-- An administrator has to sign in again first, even inside recovery.

local function loadUsers()
    local ok, users = pcall(function()
        local env = setmetatable({}, { __index = _G })
        env.sys = { sha256 = assert(loadfile("/lib/sha256.lua", nil, env))() }
        return assert(loadfile("/system/users.lua", nil, env))()
    end)
    if ok and type(users) == "table" then return users end
end

local function say(colour, text)
    term.setTextColour(colour)
    print(text)
    term.setTextColour(colors.white)
end

-- The same administrator check as getting into recovery. With no accounts (or an
-- account file that can't be read) there's nothing to protect, so it lets you through.
local function adminCheck()
    local users = loadUsers()
    if not users or users.count() == 0 then return true end
    say(colors.lightGray, "An administrator has to sign in to wipe Phoenix OS.")
    for _ = 1, 3 do
        write("Administrator: ")
        local name = (read() or ""):lower():gsub("%s", "")
        write("Password: ")
        local pass = read("\7") or ""
        local u = users.verify(name, pass)
        if u and u.admin then return true end
        local wait = users.lockedFor(name)
        say(colors.red, wait and ("Too many tries. Wait " .. wait .. "s.") or "That isn't an administrator's name and password.")
    end
    return false
end

-- Everything Phoenix OS keeps about this computer, apart from its own system files.
-- Which branch it updates from is kept, so a dev computer stays on dev. Removing
-- Phoenix OS takes its system files too, and lets floppies start programs again.
local function wipe(keepFiles, remove)
    local updateCfg
    if not remove and fs.exists("/etc/update.cfg") then
        local f = fs.open("/etc/update.cfg", "r")
        updateCfg = f.readAll()
        f.close()
    end
    local paths = { "/etc", "/opt", "/tmp" }
    if remove then
        for _, p in ipairs({ "/system", "/lib", "/apps", "/startup.lua" }) do paths[#paths + 1] = p end
    end
    for _, path in ipairs(paths) do
        if fs.exists(path) then fs.delete(path) end
    end
    if not keepFiles and fs.exists("/usr") then fs.delete("/usr") end
    if updateCfg then
        fs.makeDir("/etc")
        local f = fs.open("/etc/update.cfg", "w")
        f.write(updateCfg)
        f.close()
    end
    if remove then
        settings.unset("shell.allow_disk_startup")
        pcall(settings.save, "/.settings")
    end
end

say(colors.orange, "Wipe Phoenix OS")
if not adminCheck() then
    say(colors.red, "Nothing was wiped.")
    return
end
print()
print("What do you want to do?")
say(colors.yellow, "  1  Start again: Phoenix OS stays, and starts")
say(colors.yellow, "     again from first-run setup")
say(colors.yellow, "  2  Remove Phoenix OS: back to plain CraftOS")
write("Type 1 or 2: ")
local choice = (read() or ""):match("^%s*([12])")
if not choice then
    say(colors.lightGray, "Nothing was wiped.")
    return
end
local remove = choice == "2"
print()
write("Keep everyone's files? (y/n) ")
local keepFiles = (read() or ""):lower():sub(1, 1) == "y"
print()
if remove then
    print("Every account, setting and app is deleted, and")
    print("Phoenix OS itself is removed.")
else
    print("Every account, setting and app from the Ember")
    print("Store is deleted.")
end
if keepFiles then
    print("Files in /usr are kept.")
else
    say(colors.red, "Everyone's files will be deleted as well.")
end
say(colors.yellow, "This can't be undone.")
write("Type WIPE to go ahead: ")
if (read() or "") ~= "WIPE" then
    say(colors.lightGray, "Nothing was wiped.")
    return
end
wipe(keepFiles, remove)
say(colors.lime, remove and "Phoenix OS has been removed. Restarting..." or "Wiped. Restarting...")
sleep(2)
os.reboot()
