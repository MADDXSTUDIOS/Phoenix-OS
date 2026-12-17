-- Phoenix OS Shell: the command line. CraftOS programs (list, cd, edit, lua...) work as usual.
local user, admin = phoenix.user()
local home = "usr/" .. user
local history = {}
local running = true

term.setBackgroundColor(colors.black)
term.clear()
term.setCursorPos(1, 1)
term.setTextColor(colors.orange)
print("Phoenix OS Shell " .. phoenix.version)
term.setTextColor(colors.lightGray)
print("Type 'help' for a list of commands.")

local builtins = {}

-- Ask an administrator to sign off (User Account Control). Once they have, this
-- Shell and everything run from it has administrator rights until it's closed.
local function needAdmin(what)
    if admin then return true end
    if phoenix.elevate(what) then
        admin = true
        return true
    end
    printError("Administrator rights needed")
    return false
end

function builtins.help()
    term.setTextColor(colors.white)
    print("Phoenix commands:")
    term.setTextColor(colors.lightGray)
    print(" apps            list installed apps")
    print(" open <app>      open an app, e.g. open files")
    print(" ps              list running programs")
    print(" kill <pid>      stop a program")
    print(" whoami, ver     who you are, system version")
    print(" about           version and system info (Settings)")
    print(" elevate         run this Shell as an administrator")
    print(" update          check for and install updates")
    print(" update repair   download every system file again")
    print(" whatsnew        what changed in this version")
    if phoenix.dev then print(" update branch <name>  update from another branch") end
    print(" install <code|link> <name>  add a program")
    print(" uninstall <name>  remove a program")
    print(" tools           Shell tools from the Ember Store")
    print(" wipe            delete every account, setting and app")
    print(" lock, logoff, reboot, shutdown")
    print(" exit            close this window")
    term.setTextColor(colors.white)
    print("CraftOS commands work too:")
    term.setTextColor(colors.lightGray)
    print(" ls cd mkdir cp mv rm edit lua wget")
end

function builtins.exit() running = false end
function builtins.elevate()
    if admin then print("This Shell already has administrator rights.") return end
    if needAdmin("run this Shell as an administrator") then
        term.setTextColor(colors.lime)
        print("This Shell now has administrator rights until you close it.")
    end
end
function builtins.about() phoenix.launch("settings", "about") end
function builtins.whoami() print(user .. (admin and " (administrator)" or "")) end
function builtins.ver() print("Phoenix OS " .. phoenix.edition .. " " .. phoenix.version .. " on " .. _HOST) end

function builtins.apps()
    for _, app in ipairs(phoenix.apps()) do print(" " .. app.id .. string.rep(" ", 10 - #app.id) .. app.name) end
end

function builtins.open(id, ...)
    if not id then printError("Usage: open <app>") return end
    local ok, err = phoenix.launch(id:lower(), ...)
    if not ok then printError(err) end
end

function builtins.ps()
    print(" PID  User      Name")
    for _, p in ipairs(phoenix.proc.list()) do
        print((" %-4d %-9s %s"):format(p.pid, p.user:sub(1, 9), p.name))
    end
end

function builtins.kill(pid)
    pid = tonumber(pid)
    if not pid then printError("Usage: kill <pid>") return end
    local ok, err = phoenix.proc.kill(pid)
    if not ok then printError(err) end
end

function builtins.update(a, b)
    local update = require("update")
    if a == "branch" and phoenix.dev then
        if not b then print("Updating from: " .. update.getBranch()) return end
        if not needAdmin("change where updates come from") then return end
        local ok, err = update.setBranch(b)
        if ok then print("Updates will now come from: " .. b) else printError(err) end
        return
    end
    if not needAdmin("update Phoenix OS") then return end
    print("Installed: " .. update.describe(update.installed()))
    print("Checking " .. update.getBranch() .. "...")
    local info, err = update.check()
    if not info then printError(err) return end
    if a == "repair" then
        -- every file again, whatever's installed: for broken or edited system files
        info.full = true
        print("Repair downloads every Phoenix OS file again. Accounts and files are kept.")
        write("Repair and restart? (y/n) ")
        if (read() or ""):lower():sub(1, 1) ~= "y" then return end
    elseif not info.available and a ~= "force" then
        print("Phoenix OS is up to date.")
        return
    end
    if a ~= "repair" then
        print("Available: " .. update.describe(info) .. (info.commit and (" [" .. info.commit .. "]") or ""))
        print(#update.changed(info) .. " of " .. #info.files .. " files have changed.")
        write("Install it and restart? (y/n) ")
        if (read() or ""):lower():sub(1, 1) ~= "y" then return end
    end
    local _, y = term.getCursorPos()
    local ok, e = update.install(info, function(done, total, path)
        term.setCursorPos(1, y)
        term.clearLine()
        write(("[%d/%d] %s"):format(done, total, path or "writing files"))
    end)
    print()
    if not ok then printError(e) return end
    term.setTextColor(colors.lime)
    print("Updated. Restarting...")
    sleep(1.5)
    phoenix.power.reboot()
end

function builtins.install(source, ...)
    local name = table.concat({ ... }, " ")
    if not source or name == "" then
        print("Usage: install <pastebin code or link> <name>")
        print("e.g.   install n6T2tgzu My Program")
        return
    end
    local installer = require("installer")
    print("Downloading...")
    local id, err, why = installer.install(source, name)
    if not id and why == "exists" then
        write(err .. ". Replace it? (y/n) ")
        if read():lower():sub(1, 1) ~= "y" then return end
        id, err = installer.install(source, name, { replace = true })
    end
    if id then
        term.setTextColor(colors.lime)
        print("Installed " .. name .. ". It's in Start > Programs.")
    else
        term.setTextColor(colors.red)
        print(err)
    end
    term.setTextColor(colors.white)
end

function builtins.uninstall(...)
    local name = table.concat({ ... }, " ")
    if name == "" then print("Usage: uninstall <name>") return end
    local installer = require("installer")
    local ok, err = installer.uninstall(installer.idFor(name))
    print(ok and ("Removed " .. name .. ".") or err)
end

function builtins.whatsnew() phoenix.launch("whatsnew") end

-- Wipe: every account, setting and Store app goes, and everyone's files unless kept.
-- Needs an administrator, their password again, and WIPE typed out.
function builtins.wipe()
    if not needAdmin("wipe Phoenix OS") then return end
    term.setTextColor(colors.orange)
    print("Wipe Phoenix OS")
    term.setTextColor(colors.lightGray)
    print("Deletes every account and setting, and every app from the Ember Store. Phoenix OS then starts again from first-run setup.")
    term.setTextColor(colors.white)
    write("Keep everyone's files (documents and so on)? (y/n) ")
    local keep = (read() or ""):lower():sub(1, 1) == "y"
    if keep then
        print("Files are kept. Make an account with the same name again to get its files back.")
    else
        term.setTextColor(colors.red)
        print("Everyone's files will be deleted as well.")
    end
    term.setTextColor(colors.yellow)
    print("This can't be undone.")
    term.setTextColor(colors.white)
    write("Type WIPE to go ahead: ")
    if (read() or "") ~= "WIPE" then print("Nothing was wiped.") return end
    write("Administrator password: ")
    local ok, err = phoenix.power.wipe(read("\7") or "", keep)
    if not ok then printError(err) print("Nothing was wiped.") end
end

function builtins.lock() phoenix.power.lock() end
function builtins.logoff() phoenix.power.logoff() end

-- Shell tools from the Ember Store: commands that live in /opt/<id>, typed here.
local function tools()
    local out = {}
    if not fs.isDir("/opt") then return out end
    for _, id in ipairs(fs.list("/opt")) do
        local f = fs.open("/opt/" .. id .. "/app.cfg", "r")
        if f then
            local cfg = textutils.unserialize(f.readAll() or "") or {}
            f.close()
            if cfg.tool and type(cfg.command) == "string" and fs.exists("/opt/" .. id .. "/main.lua") then
                out[#out + 1] = { id = id, command = cfg.command, name = cfg.name, summary = cfg.summary, usage = cfg.usage }
            end
        end
    end
    table.sort(out, function(a, b) return a.command < b.command end)
    return out
end
local function refreshTools()
    for _, tl in ipairs(tools()) do
        if not builtins[tl.command] then shell.setAlias(tl.command, "/opt/" .. tl.id .. "/main.lua") end
    end
end
function builtins.tools()
    local list = tools()
    if #list == 0 then
        print("No Shell tools installed. Get some from the Ember Store (Shell tools).")
        return
    end
    for _, tl in ipairs(list) do
        term.setTextColor(colors.orange)
        write(tl.command)
        term.setTextColor(colors.lightGray)
        print("  " .. (tl.summary or tl.name or ""))
        for _, u in ipairs(type(tl.usage) == "table" and tl.usage or {}) do print("    " .. u) end
    end
    term.setTextColor(colors.white)
end

local function prompt()
    local dir = shell.dir()
    if dir == home then dir = "~" elseif dir:sub(1, #home + 1) == home .. "/" then dir = "~" .. dir:sub(#home + 1) else dir = "/" .. dir end
    term.setTextColor(colors.orange)
    write(user)
    term.setTextColor(colors.lightGray)
    write(":")
    term.setTextColor(colors.lightBlue)
    write(dir)
    term.setTextColor(colors.white)
    write("> ")
end

while running do
    term.setBackgroundColor(colors.black)
    refreshTools()
    prompt()
    local line = read(nil, history)
    if line and line:match("%S") then
        if history[#history] ~= line then history[#history + 1] = line end
        local words = {}
        for w in line:gmatch("%S+") do words[#words + 1] = w end
        local fn = builtins[words[1]]
        if fn then
            fn(table.unpack(words, 2))
        else
            shell.run(line)
        end
    end
end
