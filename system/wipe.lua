-- Phoenix OS wipe, for recovery mode (type `wipe` in CraftOS). Deletes every account,
-- every setting and every Ember Store app, so Phoenix OS starts again from first-run
-- setup. Everyone's files (/usr) go too, unless you choose to keep them.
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
-- Which branch it updates from is kept, so a dev computer stays on dev.
local function wipe(keepFiles)
    local updateCfg
    if fs.exists("/etc/update.cfg") then
        local f = fs.open("/etc/update.cfg", "r")
        updateCfg = f.readAll()
        f.close()
    end
    for _, path in ipairs({ "/etc", "/opt", "/tmp" }) do
        if fs.exists(path) then fs.delete(path) end
    end
    if not keepFiles and fs.exists("/usr") then fs.delete("/usr") end
    if updateCfg then
        fs.makeDir("/etc")
        local f = fs.open("/etc/update.cfg", "w")
        f.write(updateCfg)
        f.close()
    end
end

say(colors.orange, "Wipe Phoenix OS")
print("Deletes every account and setting, and every app")
print("from the Ember Store. Phoenix OS then starts again")
print("from first-run setup.")
print()
if not adminCheck() then
    say(colors.red, "Nothing was wiped.")
    return
end
print()
write("Keep everyone's files (documents and so on)? (y/n) ")
local keepFiles = (read() or ""):lower():sub(1, 1) == "y"
print()
if keepFiles then
    print("Files in /usr are kept. Make an account with the")
    print("same name again to get its files back.")
else
    say(colors.red, "Everyone's files will be deleted as well.")
end
say(colors.yellow, "This can't be undone.")
write("Type WIPE to go ahead: ")
if (read() or "") ~= "WIPE" then
    say(colors.lightGray, "Nothing was wiped.")
    return
end
wipe(keepFiles)
say(colors.lime, "Wiped. Restarting...")
sleep(2)
os.reboot()
