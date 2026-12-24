-- Phoenix OS Shell: the command line. CraftOS programs (list, cd, edit, lua...) work as usual.
local user, admin = phoenix.user()
local home = "usr/" .. user
local history = {}
local running = true

-- Scrollback: lines that scroll off the top are kept (the last 300), and the mouse
-- wheel or Page Up / Page Down looks back through them at the prompt.
local parent = term.current()
local saved = {}
local MAX_SAVED = 300
local sb = {}
for k, f in pairs(parent) do sb[k] = f end
sb.scroll = function(n)
    if n > 0 and parent.getLine then
        for i = 1, math.min(n, select(2, parent.getSize())) do
            local t, f, b = parent.getLine(i)
            if t then saved[#saved + 1] = { t, f, b } end
        end
        while #saved > MAX_SAVED do table.remove(saved, 1) end
    end
    return parent.scroll(n)
end
term.redirect(sb)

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
    print("   (--desktop: on the desktop, --floppy: on a floppy)")
    print(" settings [page]  open Settings, e.g. settings users")
    print(" settings guest on|off, settings wallpaper [name]")
    print(" settings label <name>  name this computer")
    print(" users            list accounts; users add|remove|reset <name>")
    print(" uninstall <name>  remove a program")
    print(" tools           Shell tools from the Ember Store")
    print(" print <file>    print a text file")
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
    local words, opts = {}, {}
    for _, w in ipairs({ ... }) do
        if w == "--desktop" then opts.desktop = true
        elseif w == "--floppy" then opts.toFloppy = true
        else words[#words + 1] = w end
    end
    local name = table.concat(words, " ")
    if not source or name == "" then
        print("Usage: install <pastebin code or link> <name>")
        print("e.g.   install n6T2tgzu My Program")
        return
    end
    local installer = require("installer")
    if opts.toFloppy then
        opts.toFloppy = nil
        opts.floppy = installer.floppies()[1]
        if not opts.floppy then printError("Put a floppy disk in a disk drive first") return end
    end
    print("Downloading...")
    local id, err, why = installer.install(source, name, opts)
    if not id and why == "exists" then
        write(err .. ". Replace it? (y/n) ")
        if read():lower():sub(1, 1) ~= "y" then return end
        opts.replace = true
        id, err = installer.install(source, name, opts)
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

-- settings: open Settings (at a page), or change a few things straight from here
local function loginCfg()
    local f = fs.open("/etc/login.cfg", "r")
    local cfg = f and textutils.unserialize(f.readAll() or "") or {}
    if f then f.close() end
    return type(cfg) == "table" and cfg or {}
end
local function onOff(v) return v == "on" or v == "yes" or v == "true" or v == "1" end
function builtins.settings(what, value, ...)
    what = what and what:lower()
    if not what then phoenix.launch("settings") return end
    if what == "guest" then
        if value ~= "on" and value ~= "off" then
            print("Guest account: " .. (loginCfg().guest and "on" or "off"))
            print("Usage: settings guest on|off")
            return
        end
        if not needAdmin("turn the guest account " .. value) then return end
        local cfg = loginCfg()
        cfg.guest = onOff(value) or nil
        local f = fs.open("/etc/login.cfg", "w")
        if not f then printError("Couldn't save the sign-in settings") return end
        f.write(textutils.serialize(cfg))
        f.close()
        term.setTextColor(colors.lime)
        print("Guest account " .. (cfg.guest and "on" or "off") .. ".")
        term.setTextColor(colors.white)
    elseif what == "wallpaper" then
        local walls = phoenix.wallpapers()
        if not value then
            local current = phoenix.settings.get("desktop.wallpaper", "logo")
            for _, wp in ipairs(walls) do print((wp.id == current and " * " or "   ") .. wp.id .. string.rep(" ", 9 - #wp.id) .. wp.name) end
            print("Usage: settings wallpaper <name>")
            return
        end
        local want = table.concat({ value, ... }, " "):lower()
        for _, wp in ipairs(walls) do
            if wp.id:lower() == want or wp.name:lower() == want then
                phoenix.settings.set("desktop.wallpaper", wp.id)
                print("Wallpaper: " .. wp.name)
                return
            end
        end
        printError("No wallpaper called " .. want .. " (settings wallpaper lists them)")
    elseif what == "label" then
        local label = table.concat({ value, ... }, " ")
        if label == "" then print("This computer: " .. (os.getComputerLabel() or "(no name)")) print("Usage: settings label <name>") return end
        if not needAdmin("rename this computer") then return end
        local ok, err = phoenix.system.setLabel(label)
        if ok == false then printError(err or "Couldn't rename it") else print("This computer is now " .. label .. ".") end
    else
        local ok, err = phoenix.launch("settings", what)
        if not ok then printError(err) end
    end
end

-- users: the accounts on this computer
function builtins.users(what, name)
    what = what and what:lower()
    if not what or what == "list" then
        for _, u in ipairs(phoenix.users.list()) do print(" " .. u.name .. (u.admin and "  (administrator)" or "")) end
        if not what then print("users add|remove|reset <name> to change them") end
        return
    end
    if not name then printError("Usage: users " .. what .. " <name>") return end
    if what == "add" then
        if not needAdmin("add an account") then return end
        write("Password for " .. name .. " (blank for none): ")
        local pass = read("*") or ""
        write("Make " .. name .. " an administrator? (y/n) ")
        local makeAdmin = (read() or ""):lower():sub(1, 1) == "y"
        local ok, err = phoenix.users.add(name, pass, makeAdmin)
        if ok then print("Added " .. name .. ".") else printError(err) end
    elseif what == "remove" then
        if not needAdmin("remove an account") then return end
        write("Remove " .. name .. "? Their files are kept. (y/n) ")
        if (read() or ""):lower():sub(1, 1) ~= "y" then return end
        local ok, err = phoenix.users.remove(name)
        if ok then print("Removed " .. name .. ".") else printError(err) end
    elseif what == "reset" then
        if not needAdmin("reset a password") then return end
        write("Temporary password for " .. name .. " (tell them it): ")
        local temp = read("*") or ""
        local ok, err = phoenix.users.resetPassword(name, temp)
        if ok then print(name .. " must choose a new password when they next sign in.") else printError(err) end
    else
        printError("Usage: users list|add|remove|reset <name>")
    end
end

-- seal [on|off]: the lock on Phoenix OS's own files. Deliberately not in 'help': it's
-- explained, with the warnings, on the help pages on the website.
function builtins.seal(arg)
    if arg == "on" then
        phoenix.seal.set(true)
        print("Sealed.")
    elseif arg == "off" then
        if not needAdmin("unseal") then return end
        write("Administrator password: ")
        local ok, err = phoenix.seal.set(false, read("\7") or "")
        if ok then
            term.setTextColor(colors.orange)
            print("Unsealed until restart or sign-out. 'seal on' seals again.")
        else
            printError(err)
        end
    else
        print(phoenix.seal.get() and "Sealed." or "Unsealed.")
    end
end

-- print <file> [copies]: print a text file on the printer used last (or the first one)
function builtins.print(file, copies)
    if not file then print("Usage: print <file> [copies]") return end
    local path = shell.resolve(file)
    if not fs.exists(path) or fs.isDir(path) then printError("No such file: " .. file) return end
    local printers = phoenix.printing.printers()
    if #printers == 0 then printError("No printer is connected") return end
    local want, pick = phoenix.settings.get("print.printer"), printers[1]
    for _, pr in ipairs(printers) do if pr.name == want then pick = pr end end
    local f = fs.open(path, "r")
    local text = f.readAll() or ""
    f.close()
    local pages = require("printing").layout(text)
    local id, err = phoenix.printing.submit({ printer = pick.name, title = fs.getName(path), pages = pages, copies = tonumber(copies) or 1 })
    if not id then printError(err) return end
    local n = math.max(1, math.floor(tonumber(copies) or 1))
    print(("Printing %s on %s: %d page%s%s."):format(fs.getName(path), pick.label, #pages, #pages == 1 and "" or "s",
        n > 1 and (", " .. n .. " copies") or ""))
    -- say straight away if it's going to sit there waiting
    local problem
    if (pick.ink or 0) <= 0 then problem = "is out of ink"
    elseif (pick.paper or 0) <= 0 then problem = "is out of paper" end
    if not problem then
        sleep(0.5)
        for _, j in ipairs(phoenix.printing.jobs()) do
            if j.id == id and j.status ~= "Waiting" and not j.status:match("^Printing") then problem = "says: " .. j.status:lower() end
        end
    end
    if problem then
        term.setTextColor(colors.yellow)
        print("Waiting: " .. pick.label .. " " .. problem .. ". It prints once that's sorted (see Print queue).")
        term.setTextColor(colors.white)
    end
end

-- cd that doesn't mind capitals: "cd documents" finds Documents.
function builtins.cd(dir)
    if not dir then print("Usage: cd <folder>") return end
    local path = shell.resolve(dir)
    if not fs.isDir(path) then
        local found = ""
        for part in path:gmatch("[^/]+") do
            local here = fs.combine(found, part)
            if not fs.isDir(here) then
                here = nil
                local ok, names = pcall(fs.list, found == "" and "/" or found)
                for _, name in ipairs(ok and names or {}) do
                    if name:lower() == part:lower() and fs.isDir(fs.combine(found, name)) then here = fs.combine(found, name) break end
                end
            end
            if not here then printError("Not a directory") return end
            found = here
        end
        path = found
    end
    shell.setDir(path)
end

-- Wipe: every account, setting and Store app goes, and everyone's files unless kept.
-- Needs an administrator, their password again, and WIPE typed out.
function builtins.wipe()
    if not needAdmin("wipe Phoenix OS") then return end
    term.setTextColor(colors.orange)
    print("Wipe Phoenix OS")
    term.setTextColor(colors.white)
    print("What do you want to do?")
    term.setTextColor(colors.yellow)
    print(" 1  Start again: Phoenix OS stays, and starts again from first-run setup")
    print(" 2  Remove Phoenix OS: back to plain CraftOS")
    term.setTextColor(colors.white)
    write("Type 1 or 2: ")
    local choice = (read() or ""):match("^%s*([12])")
    if not choice then print("Nothing was wiped.") return end
    local remove = choice == "2"
    write("Keep everyone's files? (y/n) ")
    local keep = (read() or ""):lower():sub(1, 1) == "y"
    term.setTextColor(colors.lightGray)
    print(remove and "Every account, setting and app is deleted, and Phoenix OS itself is removed."
        or "Every account, setting and app from the Ember Store is deleted.")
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
    local ok, err = phoenix.power.wipe(read("\7") or "", keep, remove)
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

-- Tab completes, and a grey suggestion shows as you type: Phoenix's own commands,
-- what goes after them, then programs and files like CraftOS's shell.
local SUB = {
    settings = { "guest", "wallpaper", "label", "personalise", "users", "updates", "display", "devices", "storage", "sharing", "security", "about" },
    users = { "list", "add", "remove", "reset" },
    update = { "repair", "branch" },
    seal = { "on", "off" },
}
local function complete(line)
    if line == "" then return {} end -- no suggestion until something's typed
    local first, rest = line:match("^(%S*)(.*)$")
    local out = {}
    if rest == "" then
        for name in pairs(builtins) do
            if name ~= "seal" and #name > #first and name:sub(1, #first) == first then out[#out + 1] = name:sub(#first + 1) .. " " end
        end
        table.sort(out)
    else
        local args = rest:match("^%s+(.*)$") or ""
        local opts = SUB[first]
        if first == "open" then
            opts = {}
            for _, app in ipairs(phoenix.apps()) do opts[#opts + 1] = app.id end
        end
        if opts and not args:find(" ") then
            for _, o in ipairs(opts) do
                if #o > #args and o:sub(1, #args) == args then out[#out + 1] = o:sub(#args + 1) end
            end
            table.sort(out)
            return out
        end
    end
    if shell.complete then
        for _, c in ipairs(shell.complete(line) or {}) do out[#out + 1] = c end
    end
    return out
end

-- looking back through the scrollback: off = how many lines up from the bottom
local function scrollView()
    local off, screen, cx, cy, blink = 0, nil, nil, nil, nil
    local function show()
        local w, h = parent.getSize()
        local all = {}
        for _, l in ipairs(saved) do all[#all + 1] = l end
        for _, l in ipairs(screen) do all[#all + 1] = l end
        local first = #all - h - off + 1
        for y = 1, h do
            local l = all[first + y - 1]
            parent.setCursorPos(1, y)
            if l then parent.blit(l[1]:sub(1, w), l[2]:sub(1, w), l[3]:sub(1, w))
            else parent.blit((" "):rep(w), ("0"):rep(w), ("f"):rep(w)) end
        end
        if off > 0 then
            local tag = " \24 " .. off .. " lines up "
            parent.setCursorPos(w - #tag + 1, 1)
            parent.blit(tag, ("f"):rep(#tag), ("8"):rep(#tag))
        end
    end
    local function back()
        if off == 0 then return end
        off = 0
        show()
        parent.setCursorPos(cx, cy)
        parent.setCursorBlink(blink)
    end
    while true do
        local ev, a = os.pullEvent()
        local step = (ev == "mouse_scroll" and -a * 3) or (ev == "key" and a == keys.pageUp and 10) or (ev == "key" and a == keys.pageDown and -10) or 0
        if step ~= 0 then
            local _, h = parent.getSize()
            if off == 0 then
                screen = {}
                for y = 1, h do local t, f, b = parent.getLine(y) screen[y] = { t, f, b } end
                cx, cy = parent.getCursorPos()
                blink = parent.getCursorBlink and parent.getCursorBlink() or true
            end
            off = math.max(0, math.min(off + step, #saved))
            parent.setCursorBlink(off == 0 and blink)
            if off == 0 then back() else show() end
        elseif ev == "key" or ev == "char" or ev == "paste" or ev == "term_resize" then
            back()
        end
    end
end

while running do
    term.setBackgroundColor(colors.black)
    refreshTools()
    prompt()
    local line
    parallel.waitForAny(scrollView, function() line = read(nil, history, complete) end)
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
