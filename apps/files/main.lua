-- Files: browse folders and work with what's in them.
-- Double-click opens (text files in the Text Viewer, folders here). Right-click for
-- everything else: open, edit, run, cut, copy, paste, rename, delete, new, shortcuts.
-- Started with "::bin" it shows the Recycle Bin instead. With nothing (or "::pc") it
-- opens on This Computer: your folders, this computer's storage, and anything in a
-- disk drive (floppies to open or eject, music discs to play).
local ui = require("ui")
local trash = require("trash")
local t = term.current()
local user = phoenix.user()
local arg = ...
local binMode = arg == "::bin"
local PC = "::pc" -- This Computer, the page above the top folder
local dir = PC
if not binMode and type(arg) == "string" and arg ~= PC then
    dir = "/" .. fs.combine(arg, "")
    if not fs.isDir(dir) then dir = PC end
end
local function pcMode() return dir == PC and not binMode end
local DESKTOP = "/usr/" .. user .. "/desktop"
local CLIP = "/tmp/.clipboard-" .. user

local form = ui.form(t)
local list, entries, status

local function human(n)
    if n >= 1048576 then return ("%.1f MB"):format(n / 1048576) end
    if n >= 1024 then return ("%.1f KB"):format(n / 1024) end
    return n .. " B"
end

-- A little coloured icon before each name, by kind of file
local ICON_DIR, ICON_DRIVE = { "\143", colors.orange }, { "\140", colors.gray }
local KINDS = {
    lua = { "\187", colors.blue }, lnk = { "\26", colors.gray }, nfp = { "\4", colors.magenta },
    txt = { "\140", colors.lightBlue }, md = { "\140", colors.lightBlue }, log = { "\140", colors.lightBlue },
}
local function iconFor(name)
    local k = KINDS[(name:match("%.([%w_]+)$") or ""):lower()]
    return k or { "\140", colors.lightGray }
end
local function row(text, icon, fg)
    return { text = " " .. text, icon = icon[1], iconFg = icon[2], fg = fg }
end

local function try(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then ui.message(t, "Files", tostring(err)) end
    return ok
end

------------------------------------------------------------------ listing
-- What's in the open folder when it was last listed, so changes made elsewhere (a
-- file saved from Editor, say) can be spotted and shown.
local seen
local function snapshot()
    if pcMode() or binMode then return nil end
    local ok, names = pcall(fs.list, dir)
    if not ok then return nil end
    table.sort(names)
    return dir .. "|" .. table.concat(names, "|")
end

local function load()
    seen = snapshot()
    local w = list.w
    entries = {}
    local items = {}
    local nameW = math.max(8, w - 13)
    if binMode then
        for _, item in ipairs(trash.list()) do
            entries[#entries + 1] = item
            local from = item.from and fs.getDir(item.from) or "?"
            items[#items + 1] = row(("%-" .. math.max(4, nameW - 4) .. "s %s"):format(
                item.name:sub(1, math.max(4, nameW - 4)), ("/" .. from):sub(1, 14)), item.dir and ICON_DIR or iconFor(item.name))
        end
        list:setItems(items)
        status.text = #entries == 0 and "The Recycle Bin is empty" or (#entries .. (#entries == 1 and " item" or " items"))
        phoenix.window.setTitle("Recycle Bin")
        return
    end
    if pcMode() then
        local home = "/usr/" .. user
        local function right(left, r)
            return left .. (" "):rep(math.max(1, w - 4 - #left - #r)) .. r
        end
        local function header(text)
            entries[#entries + 1] = { header = true }
            items[#items + 1] = { text = text, fg = colors.gray }
        end
        local function add(e, text, icon, fg)
            entries[#entries + 1] = e
            items[#items + 1] = row(text, icon, fg)
        end
        header("Your folders")
        add({ go = home }, right("Home", home), ICON_DIR)
        if fs.isDir(home .. "/documents") then add({ go = home .. "/documents" }, "Documents", ICON_DIR) end
        if fs.isDir(home .. "/desktop") then add({ go = home .. "/desktop" }, "Desktop", ICON_DIR) end
        if fs.isDir(home .. "/downloads") then add({ go = home .. "/downloads" }, "Downloads", ICON_DIR) end
        header("Drives")
        local free, cap = fs.getFreeSpace("/"), fs.getCapacity and fs.getCapacity("/")
        local room = human(free) .. " free" .. (cap and (" of " .. human(cap)) or "")
        if #room + 15 > w - 4 then room = human(free) .. " free" end
        add({ go = "/" }, right("This computer", room), ICON_DRIVE)
        local drives = 0
        for _, side in ipairs(peripheral.getNames()) do
            if peripheral.getType(side) == "drive" then
                drives = drives + 1
                if disk.hasData(side) then
                    local mount = "/" .. disk.getMountPath(side)
                    local label = disk.getLabel(side) or "Floppy disk"
                    add({ go = mount, side = side, floppy = true, label = label },
                        right(label .. " (" .. phoenix.devices.name(side) .. ")", human(fs.getFreeSpace(mount) or 0) .. " free"), ICON_DRIVE)
                elseif disk.hasAudio(side) then
                    add({ side = side, audio = true }, right((disk.getAudioTitle(side) or "Music disc") .. " (" .. phoenix.devices.name(side) .. ")", "Music disc"), { "\14", colors.purple })
                else
                    add({ side = side, empty = true }, "Empty drive (" .. phoenix.devices.name(side) .. ")", ICON_DRIVE, colors.gray)
                end
            end
        end
        -- Network drives get their own section here when there are any (Enterprise).
        list:setItems(items)
        status.text = drives == 0 and "No disk drives attached" or (drives .. (drives == 1 and " disk drive" or " disk drives"))
        phoenix.window.setTitle("This Computer - Files")
        return
    end
    local ok, names = pcall(fs.list, dir)
    if not ok then names = {} end
    local dirs, files = {}, {}
    for _, name in ipairs(names) do
        if name:sub(1, 1) ~= "." then
            local path = fs.combine(dir, name)
            if fs.isDir(path) then dirs[#dirs + 1] = name else files[#files + 1] = name end
        end
    end
    local function byName(a, b) return a:lower() < b:lower() end
    table.sort(dirs, byName)
    table.sort(files, byName)
    for _, name in ipairs(dirs) do
        entries[#entries + 1] = { name = name, dir = true }
        items[#items + 1] = row(("%-" .. nameW .. "s%8s"):format(name:sub(1, nameW), "Folder"), ICON_DIR)
    end
    for _, name in ipairs(files) do
        local size = fs.getSize(fs.combine(dir, name))
        local shown = name:match("%.lnk$") and name:sub(1, -5) or name
        entries[#entries + 1] = { name = name, size = size }
        items[#items + 1] = row(("%-" .. nameW .. "s%8s"):format(shown:sub(1, nameW), human(size)), iconFor(name))
    end
    list:setItems(items)
    local free = fs.getFreeSpace(dir)
    status.text = #entries .. (#entries == 1 and " item" or " items") .. (type(free) == "number" and ("   " .. human(free) .. " free") or "")
    phoenix.window.setTitle((dir == "/" and "/" or fs.getName(dir)) .. " - Files")
end

local function selected() return entries[list.sel] end
-- The selected file or folder, for Cut, Copy, Delete and the like. (On This
-- Computer the rows are drives and places, not files: nothing for those to act on.)
local function selectedFile()
    local e = entries[list.sel]
    if not e or type(e.name) ~= "string" or e.go or e.header then return nil end
    return e
end
local function pathOf(e) return "/" .. fs.combine(dir, e.name) end

local layout
local dragPlaces, dragNav -- the places pane, for dropping things on
local press, dragging -- a file or folder being dragged to another folder

-- Show a folder, This Computer (PC) or the Recycle Bin ("::bin"). Each has its own
-- command bar, so switching between them lays the window out again. Back and Forward
-- remember where you've been.
local back, forward = {}, {}
local function here() return binMode and "::bin" or dir end
local function show(d, fromHistory)
    if d ~= here() and not fromHistory then
        back[#back + 1] = here()
        forward = {}
    end
    local was = (binMode and "b" or "") .. (pcMode() and "p" or "")
    if d == "::bin" then binMode = true else binMode, dir = false, d end
    if was ~= (binMode and "b" or "") .. (pcMode() and "p" or "") then layout() else load() end
end

local function go(path)
    if path == PC or path == "::bin" then show(path)
    elseif fs.isDir(path) then show("/" .. fs.combine(path, ""))
    else ui.message(t, "Files", "Can't open that folder.") end
end

local function goBack()
    if #back == 0 then return end
    forward[#forward + 1] = here()
    show(table.remove(back), true)
end

local function goForward()
    if #forward == 0 then return end
    back[#back + 1] = here()
    show(table.remove(forward), true)
end

local function up()
    if binMode or pcMode() then return end
    if dir == "/" then go(PC) else go("/" .. fs.getDir(dir)) end
end

-- This Computer: drives
local function eject()
    local e = selected()
    if not e or not e.side or e.empty then return end
    disk.eject(e.side)
    load()
end

local function play()
    local e = selected()
    if not e or not e.audio then return end
    disk.playAudio(e.side)
    status.text = "Playing " .. (disk.getAudioTitle(e.side) or "the disc") .. "."
end

local function stop()
    local e = selected()
    if e and e.audio then disk.stopAudio(e.side) status.text = "Stopped." end
end

local function relabel()
    local e = selected()
    if not e or not e.floppy then return end
    local name = ui.prompt(t, "Rename disk", "Disk name:", e.label)
    if name then
        disk.setLabel(e.side, name:match("%S") and name or nil)
        load()
    end
end

------------------------------------------------------------------ actions
local function open()
    local e = selected()
    if not e then return end
    if pcMode() then
        if e.go then go(e.go) elseif e.audio then play() end
        return
    end
    if e.dir then go(pathOf(e)) return end
    local ok, err = phoenix.open(pathOf(e))
    if not ok then ui.message(t, "Files", tostring(err)) end
end

local function edit()
    local e = selectedFile()
    if not e or e.dir then return end
    phoenix.open(pathOf(e), "edit")
end

local function view()
    local e = selectedFile()
    if not e or e.dir then return end
    phoenix.open(pathOf(e), "view")
end

local function run()
    local e = selectedFile()
    if not e or e.dir then return end
    local ok, err = phoenix.run(pathOf(e))
    if not ok then ui.message(t, "Files", tostring(err)) end
end

-- A name for a file or folder here: just a name, never a path ("../x" or "a/b"
-- would put it somewhere else entirely).
local function badName(name)
    if name == "." or name == ".." or name:find("[/\\:*?\"<>|]") then
        ui.message(t, "Files", "A name can't be . or .. or contain / \\ : * ? \" < > |")
        return true
    end
end

local function newFolder()
    local name = ui.prompt(t, "New folder", "Folder name:")
    if name and name:match("%S") and not badName(name) then
        if try(fs.makeDir, fs.combine(dir, name)) then load() end
    end
end

local function newFile()
    local name = ui.prompt(t, "New text file", "File name:", "untitled.txt")
    if not name or not name:match("%S") or badName(name) then return end
    local p = fs.combine(dir, name)
    if fs.exists(p) then ui.message(t, "Files", name .. " already exists.") return end
    local ok = try(function()
        local f = assert(fs.open(p, "w"))
        f.close()
    end)
    if ok then
        load()
        phoenix.open("/" .. p, "edit")
    end
end

local function newItem()
    local kind = ui.message(t, "New", "What do you want to make?", { "Text file", "Folder", "Cancel" })
    if kind == 1 then newFile() elseif kind == 2 then newFolder() end
end

local function rename()
    local e = selectedFile()
    if not e then return end
    local name = ui.prompt(t, "Rename", "New name:", e.name)
    if name and name:match("%S") and name ~= e.name and not badName(name) then
        if fs.exists(fs.combine(dir, name)) then ui.message(t, "Files", name .. " already exists.") return end
        if try(fs.move, pathOf(e), fs.combine(dir, name)) then load() end
    end
end

-- Delete goes to the Recycle Bin. If that can't be done (say, a read-only disk),
-- offer to delete for good instead.
local function delete()
    local e = selectedFile()
    if not e then return end
    local ok, err = trash.put(pathOf(e))
    if not ok and tostring(err):find("needs this folder", 1, true) then
        ui.message(t, "Delete", "'" .. e.name .. "' can't be deleted: Phoenix OS needs it. Delete what's inside it instead.")
    elseif not ok then
        if ui.message(t, "Delete", "'" .. e.name .. "' can't go in the Recycle Bin (" .. tostring(err) .. "). Delete it for good?", { "Delete", "Cancel" }) == 1 then
            try(fs.delete, pathOf(e))
        end
    end
    load()
    if dir == DESKTOP then phoenix.refreshDesktop() end
end

-- Clipboard: one thing at a time, shared between Files windows, kept in /tmp.
local function readClip()
    local f = fs.open(CLIP, "r")
    if not f then return nil end
    local c = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(c) ~= "table" or type(c.path) ~= "string" or not fs.exists(c.path) then return nil end
    return c
end

local function setClip(mode)
    local e = selectedFile()
    if not e then return end
    local f = fs.open(CLIP, "w")
    if not f then return end
    f.write(textutils.serialize({ mode = mode, path = pathOf(e) }))
    f.close()
    status.text = (mode == "cut" and "Cut " or "Copied ") .. e.name .. ". Paste it into a folder."
end

local function paste()
    if dir == PC or dir == "::bin" then return end -- nowhere to paste into
    local c = readClip()
    if not c then return end
    if c.mode == "cut" and fs.getDir(c.path) == fs.combine(dir, "") then return end -- same folder, nothing to do
    local target = dir
    if fs.combine(target, "") == fs.combine(c.path, "") or ("/" .. fs.combine(target, "")):sub(1, #c.path + 1) == c.path .. "/" then
        ui.message(t, "Paste", "A folder can't go inside itself.")
        return
    end
    local name = trash.freeName(target, fs.getName(c.path))
    local ok = try(c.mode == "cut" and fs.move or fs.copy, c.path, fs.combine(target, name))
    if ok and c.mode == "cut" then fs.delete(CLIP) end
    load()
    if dir == DESKTOP then phoenix.refreshDesktop() end
end

-- A shortcut on the desktop pointing at the selected file or folder.
local function shortcut()
    local e = selectedFile()
    if not e then return end
    if not fs.isDir(DESKTOP) then fs.makeDir(DESKTOP) end
    local label = e.name:gsub("%.lnk$", "")
    local file = trash.freeName(DESKTOP, label .. ".lnk")
    local f = fs.open(fs.combine(DESKTOP, file), "w")
    if not f then ui.message(t, "Files", "Couldn't make the shortcut.") return end
    f.write(textutils.serialize({ name = label, target = pathOf(e) }))
    f.close()
    phoenix.refreshDesktop()
    status.text = e.name .. " is on your desktop."
end

-- A place from the side panel (Documents, Downloads, a floppy...) as a desktop shortcut.
local function placeToDesktop(name, path)
    if not fs.isDir(DESKTOP) then fs.makeDir(DESKTOP) end
    local file = trash.freeName(DESKTOP, name .. ".lnk")
    local f = fs.open(fs.combine(DESKTOP, file), "w")
    if not f then ui.message(t, "Files", "Couldn't make the shortcut.") return end
    f.write(textutils.serialize({ name = name, target = path }))
    f.close()
    phoenix.refreshDesktop()
    status.text = name .. " is on your desktop."
end

-- Recycle Bin view
local function restore()
    local e = selected()
    if not e then return end
    local ok, err = trash.restore(e.id)
    if not ok then ui.message(t, "Recycle Bin", tostring(err)) end
    load()
    phoenix.refreshDesktop()
end

local function purge()
    local e = selected()
    if not e then return end
    if ui.message(t, "Delete for good", "Delete '" .. e.name .. "' for good? This can't be undone.", { "Delete", "Cancel" }) == 1 then
        local ok, err = trash.purge(e.id)
        if not ok then ui.message(t, "Recycle Bin", tostring(err)) end
        load()
    end
end

local function emptyBin()
    if #entries == 0 then return end
    if ui.message(t, "Empty Recycle Bin", "Delete all " .. #entries .. " items for good? This can't be undone.", { "Empty", "Cancel" }) == 1 then
        trash.empty()
        load()
    end
end

------------------------------------------------------------------ send to another computer
-- File share: find nearby Phoenix computers, pick one, and wait while the person
-- there accepts. Esc stops waiting.
-- Print a text file straight from Files (same print box as Text Editor).
local function printFile()
    local e = selectedFile()
    if not e or e.dir then return end
    local path = pathOf(e)
    if fs.getSize(path) > 64 * 1024 then ui.message(t, "Print", e.name .. " is too big to print.") return end
    local f = fs.open(path, "r")
    if not f then ui.message(t, "Print", "Couldn't open " .. e.name .. ".") return end
    local text = f.readAll() or ""
    f.close()
    if text:find("[%z\1-\8\14-\31]") then
        ui.message(t, "Print", e.name .. " isn't a text file, so it can't be printed.")
        return
    end
    require("printing").text(t, e.name, text)
end

local function sendTo()
    local e = selectedFile()
    if not e or e.header or e.go then return end
    local path = pathOf(e)
    local ok, err = phoenix.share.find()
    if not ok then ui.message(t, "Send to", err) return end
    status.text = "Looking for nearby computers..."
    form:draw()
    local found, order = {}, {}
    local timer = os.startTimer(1.5)
    while true do
        local ev = { os.pullEvent() }
        if ev[1] == "timer" and ev[2] == timer then break end
        if ev[1] == "phoenix_share" and ev[2] == "found" and not found[ev[3]] then
            found[ev[3]] = { id = ev[3], name = ev[4], accepting = ev[5] }
            order[#order + 1] = found[ev[3]]
        end
    end
    load()
    if #order == 0 then
        phoenix.share.stop()
        ui.message(t, "Send to", "No Phoenix computers found nearby. The other computer needs a modem too, and has to be in range.")
        return
    end
    table.sort(order, function(a, b) return a.name:lower() < b.name:lower() end)
    local items = {}
    for i, c in ipairs(order) do
        items[i] = { text = " " .. c.name .. "  #" .. tostring(c.id) .. (c.accepting and "" or "  (not accepting)"), fg = c.accepting and colors.black or colors.gray }
    end
    local pick = ui.choose(t, "Send " .. e.name, "Send to which computer?", items, "Send")
    if not pick then phoenix.share.stop() return end
    local c = order[pick]
    local xfer, why = phoenix.share.send(c.id, { path })
    if not xfer then
        phoenix.share.stop()
        ui.message(t, "Send to", why)
        return
    end
    status.text = "Waiting for " .. c.name .. " to accept... (Esc to stop)"
    form:draw()
    local result
    timer = os.startTimer(65)
    while true do
        local ev = { os.pullEvent() }
        if ev[1] == "timer" and ev[2] == timer then result = "nobody answered" break end
        if ev[1] == "key" and ev[2] == keys.escape then result = "stopped" break end
        if ev[1] == "phoenix_share" and ev[3] == xfer then
            if ev[2] == "answer" and not ev[4] then result = c.name .. " " .. tostring(ev[5]) break end
            if ev[2] == "answer" then
                status.text = "Sending to " .. c.name .. "..."
                form:draw()
            elseif ev[2] == "done" then
                result = ev[4] and "sent" or (c.name .. " " .. tostring(ev[5] or "couldn't save it"))
                break
            end
        end
    end
    phoenix.share.cancel(xfer)
    phoenix.share.stop()
    load()
    form:draw()
    if result == "sent" then
        status.text = e.name .. " sent to " .. c.name .. "."
    elseif result ~= "stopped" then
        ui.message(t, "Send to", e.name .. " wasn't sent: " .. result .. ".")
    end
end

------------------------------------------------------------------ right-click menu
local function menu(idx, x, y)
    local cx, cy = list.x + x - list.x, y
    local items
    if pcMode() then
        local e = idx and entries[idx]
        if not e or e.header then return end
        if e.audio then
            items = { { "Play", play }, { "Stop", stop }, { "-" }, { "Eject", eject } }
        elseif e.floppy then
            items = { { "Open", open }, { "Rename disk", relabel }, { "-" }, { "Eject", eject } }
        elseif e.empty then
            return
        else
            items = { { "Open", open } }
        end
    elseif binMode then
        if not idx then
            items = { { "Empty Recycle Bin", emptyBin, disabled = #entries == 0 } }
        else
            items = { { "Restore", restore }, { "-" }, { "Delete for good", purge } }
        end
    elseif idx then
        local e = entries[idx]
        local lua = not e.dir and e.name:lower():match("%.lua$") ~= nil
        items = {
            { lua and "Run" or "Open", open },
            { "Edit", edit, disabled = e.dir },
            lua and { "View code", view } or { "Run", run, disabled = e.dir or e.name:match("%.lnk$") ~= nil },
            { "-" },
            { "Cut", function() setClip("cut") end },
            { "Copy", function() setClip("copy") end },
            { "Paste", paste, disabled = readClip() == nil },
            { "-" },
            { "Rename", rename },
            { "Delete", delete },
            { "Add to desktop", shortcut, disabled = dir == DESKTOP },
            { "-" },
            { "Send to computer...", sendTo },
            { "Print...", printFile, disabled = e.dir or e.name:match("%.lnk$") ~= nil },
        }
    else
        items = {
            { "New text file", newFile },
            { "New folder", newFolder },
            { "-" },
            { "Paste", paste, disabled = readClip() == nil },
            { "Refresh", load },
        }
    end
    ui.contextMenu(t, cx, cy, items)
end

------------------------------------------------------------------ layout
-- The window, Windows-style: back / forward / up and the address on top, a command
-- bar under it, places down the left (when there's room), the files with a header,
-- and a status bar along the bottom.
local function places()
    local home = "/usr/" .. user
    local out = {
        { "Home", home }, { "Documents", home .. "/documents" }, { "Desktop", DESKTOP },
        { "Downloads", home .. "/downloads" },
        { "Computer", PC }, { "Recycle Bin", "::bin" },
    }
    for i = #out, 1, -1 do
        local p = out[i][2]
        if p ~= PC and p ~= "::bin" and not fs.isDir(p) then table.remove(out, i) end
    end
    -- floppy disks in any drive (on a side or the network), after Computer
    local at = #out
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "drive" and disk.hasData(side) then
            local mount = disk.getMountPath(side)
            if mount then
                table.insert(out, at, { disk.getLabel(side) or "Floppy disk", "/" .. mount, drive = true })
                at = at + 1
            end
        end
    end
    return out
end

-- The address bar: where you are, as steps you can tap to go back up to.
local function crumbs()
    if binMode then return { { "Recycle Bin", "::bin" } } end
    if pcMode() then return { { "This Computer", PC } } end
    local home = "/usr/" .. user
    local out, path, rest = { { "Computer", "/" } }, "", dir
    if dir == home or dir:sub(1, #home + 1) == home .. "/" then
        out, path, rest = { { "Home", home } }, home, dir:sub(#home + 1)
    end
    for part in rest:gmatch("[^/]+") do
        path = path .. "/" .. part
        out[#out + 1] = { part, path }
    end
    return out
end

layout = function()
    local w, h = t.getSize()
    form:clear()
    local navW = w >= 50 and 16 or 0 -- places down the left, when there's room
    local lx = navW + 1
    form.paint = function()
        t.setBackgroundColor(colors.lightGray)
        t.setCursorPos(1, 1)
        t.write((" "):rep(w))
        t.setCursorPos(1, h)
        t.write((" "):rep(w))
        t.setBackgroundColor(colors.white)
        for y = 2, h - 1 do
            t.setCursorPos(1, y)
            t.write((" "):rep(w))
        end
        if navW > 0 then
            t.setTextColor(colors.lightGray)
            for y = 3, h - 1 do
                t.setCursorPos(navW, y)
                t.write("\149")
            end
        end
        t.setCursorPos(lx, 3)
        t.setTextColor(colors.gray)
        local head = pcMode() and "" or "   Name"
        t.write(ui.fit(head, w - lx + 1))
        if not binMode and not pcMode() and w - lx > 12 then
            t.setCursorPos(w - 5, 3)
            t.write("Size")
        end
    end
    -- back, forward, up
    local function nav(x, text, fn)
        form:add(ui.button({ x = x, y = 1, w = 3, text = text, bg = colors.lightGray, focusable = false, onClick = fn }))
    end
    nav(1, "\27", goBack)
    nav(4, "\26", goForward)
    nav(7, "\24", up)
    -- the address
    form:add({
        x = 11, y = 1, w = w - 14, h = 1,
        hit = function(self, x, y) return y == self.y and x >= self.x and x < self.x + self.w end,
        draw = function(self, tt)
            tt.setCursorPos(self.x, self.y)
            tt.setBackgroundColor(colors.white)
            local list = crumbs()
            self.spots = {}
            local text, x = " ", self.x + 1
            for i, c in ipairs(list) do
                local label = c[1] .. (i < #list and " \16 " or "")
                self.spots[#self.spots + 1] = { x1 = x, x2 = x + #c[1] - 1, to = c[2] }
                text = text .. label
                x = x + #label
            end
            -- too long: keep the end (where you are)
            if #text > self.w then text = "\171" .. text:sub(#text - self.w + 2) end
            tt.setTextColor(colors.black)
            tt.write(ui.fit(text, self.w))
        end,
        click = function(self, _, x)
            for _, spot in ipairs(self.spots or {}) do
                if x >= spot.x1 and x <= spot.x2 and spot.to ~= here() then go(spot.to) return end
            end
            if binMode or pcMode() then return end
            local typed = ui.prompt(t, "Go to", "Folder:", dir)
            if typed and typed:match("%S") then go(typed) end
        end,
    })
    form:add(ui.button({ x = w - 2, y = 1, w = 3, text = "@", bg = colors.lightGray, focusable = false, onClick = function() load() end }))
    -- the command bar (as many as fit; everything's on the right-click menu too)
    local x = 2
    local function button(text, fn)
        if x + #text - 1 > w - 1 then return end
        form:add(ui.button({ x = x, y = 2, text = text, bg = colors.white, fg = colors.black, focusable = false, onClick = fn }))
        x = x + #text + 2
    end
    if binMode then
        button("Restore", restore)
        button("Delete", purge)
        button("Empty bin", emptyBin)
    elseif pcMode() then
        button("Open", open)
        button("Eject", eject)
        button("Play", play)
        button("Stop", stop)
    else
        button("+ New", newItem)
        button("Open", open)
        button("Cut", function() setClip("cut") end)
        button("Copy", function() setClip("copy") end)
        button("Paste", paste)
        button("Rename", rename)
        button("Delete", delete)
        button("Edit", edit)
    end
    -- places down the left
    if navW > 0 then
        local list = places()
        local items, sel = {}, 0
        for i, p in ipairs(list) do
            local icon = (p[2] == PC or p.drive) and ICON_DRIVE or (p[2] == "::bin" and { "\127", colors.gray } or ICON_DIR)
            items[i] = { text = " " .. p[1], icon = icon[1], iconFg = icon[2] }
            if p[2] == here() then sel = i end
        end
        dragPlaces = list
        local navList = form:add(ui.list({ x = 1, y = 3, w = navW - 1, h = h - 3, items = items, sel = sel,
            onSelect = function(_, i) go(list[i][2]) end }))
        navList.focusable = false
        dragNav = navList
        -- right-click a place: open it, or put it on the desktop (without going there first)
        local navClick = navList.click
        navList.click = function(self, button, mx, my)
            if button ~= 2 then return navClick(self, button, mx, my) end
            local place = list[self.top + (my - self.y)]
            if not place then return end
            local canAdd = place[2] ~= PC and place[2] ~= "::bin" and place[2] ~= DESKTOP
            ui.contextMenu(t, mx, my, {
                { "Open", function() go(place[2]) end },
                { "Add to desktop", function() placeToDesktop(place[1], place[2]) end, disabled = not canAdd },
            })
        end
    else
        dragNav = nil
    end
    list = form:add(ui.list({
        x = lx, y = 4, w = w - lx + 1, h = math.max(1, h - 4),
        onOpen = binMode and restore or open,
        onMenu = function(_, idx, mx, my) menu(idx, mx, my) end,
    }))
    status = form:add(ui.label({ x = 2, y = h, w = w - 2, text = "", fg = colors.gray, bg = colors.lightGray }))
    form:setFocus(list)
    -- pressing on a file or folder: it might be the start of dragging it somewhere
    local click = list.click
    list.click = function(self, button, x, y)
        click(self, button, x, y)
        local i = self.top + (y - self.y)
        local e = entries[i]
        press = (button == 1 and not pcMode() and not binMode and e and not e.header and not e.go) and { idx = i, x = x, y = y } or nil
        dragging = false
    end
    load()
end

form.onResize = layout
-- disks going in and out: keep This Computer up to date
-- What's in the open folder, so changes made elsewhere (a file saved from Editor,
-- say) show up by themselves.
-- Phoenix also says straight away when anything changes ("phoenix_fs"), so a file
-- cut from one window disappears from it as it lands in another.
local watch, watchAt = os.startTimer(2), os.clock()
phoenix.watchFiles()
form.onEvent = function(ev, id)
    if ev == "disk" or ev == "disk_eject" or ev == "peripheral" or ev == "peripheral_detach" then
        -- the disk being looked at was taken out: back to This Computer
        if not binMode and dir ~= PC and not fs.isDir(dir) then dir = PC end
        if dragNav then layout() elseif pcMode() then load() end -- (the side panel lists disks too)
    end
    if (ev == "timer" and id == watch) or ev == "phoenix_fs" then
        -- a pop-up box can swallow the timer: start it again if it's gone quiet
        if ev == "timer" or os.clock() - watchAt > 3 then watch, watchAt = os.startTimer(2), os.clock() end
        local now = snapshot()
        if now and seen and now ~= seen then
            -- same folder, different contents: list it again, keeping the selection if possible
            local keep = list.sel > 0 and entries[list.sel] and entries[list.sel].name
            load()
            if keep then
                for i, e in ipairs(entries) do if e.name == keep then list:select(i) break end end
            end
        end
    end
end
------------------------------------------------------------------ drag and drop
-- Drag a file or folder onto a folder in the list, or a place down the side, to move
-- it there (to another drive: copied, like Windows). The Recycle Bin deletes it.
local function dropTarget(x, y)
    local e0 = press and entries[press.idx]
    if not e0 then return nil end
    if x >= list.x and x < list.x + list.w and y >= list.y and y < list.y + list.h then
        local i = list.top + (y - list.y)
        local e = entries[i]
        if e and e.dir and i ~= press.idx then return "/" .. fs.combine(dir, e.name), e.name end
        return nil
    end
    if dragNav and x >= dragNav.x and x < dragNav.x + dragNav.w and y >= dragNav.y and y < dragNav.y + dragNav.h then
        local place = dragPlaces[dragNav.top + (y - dragNav.y)]
        if not place or place[2] == PC then return nil end
        if place[2] == "::bin" then return "::bin", "the Recycle Bin" end
        local from = pathOf(e0)
        local to = "/" .. fs.combine(place[2], "")
        if to == "/" .. fs.combine(dir, "") or to == from or to:sub(1, #from + 1) == from .. "/" then return nil end
        return to, place[1]
    end
end

local function drop(target, idx)
    local e = entries[idx]
    if not e then return end
    if target == "::bin" then
        list.sel = idx
        delete()
        return
    end
    local from = pathOf(e)
    local to = fs.combine(target, e.name)
    if fs.exists(to) then ui.message(t, "Files", e.name .. " is already there.") return end
    local copy = fs.getDrive(from) ~= fs.getDrive(target)
    local ok = try(copy and fs.copy or fs.move, from, to)
    load()
    if ok then status.text = e.name .. (copy and " copied to " or " moved to ") .. fs.getName(target) .. "." end
end

local onEvent = form.onEvent
form.onEvent = function(ev, a, x, y)
    if ev == "mouse_drag" and press then
        if not dragging and (y ~= press.y or math.abs(x - press.x) >= 2) then dragging = true end
        if dragging then
            local e = entries[press.idx]
            local target, name = dropTarget(x, y)
            status.text = target and ((target ~= "::bin" and fs.getDrive(pathOf(e)) ~= fs.getDrive(target) and "Copy " or "Move ") .. e.name .. " to " .. name)
                or ("Moving " .. e.name .. ": drop it on a folder")
        end
        return
    elseif ev == "mouse_up" and press then
        local target = dragging and dropTarget(x, y)
        local was, idx = dragging, press.idx
        press, dragging = nil, false
        if target then drop(target, idx)
        elseif was then
            -- let go over another Files window: it gets the file
            local e = entries[idx]
            if e and e.name and not e.go and not e.header and phoenix.window.dropFiles({ pathOf(e) }, x, y) then
                status.text = ""
            else
                load()
            end
        end
        return
    elseif ev == "phoenix_drop" then
        -- files dragged here from another Files window: into the folder under the
        -- pointer, or this one (to another drive: copied, like Windows)
        local paths = textutils.unserialize(a or "") or {}
        if binMode or pcMode() then status.text = "Drop it in a folder." return end
        local target = "/" .. fs.combine(dir, "")
        if x and y and x >= list.x and x < list.x + list.w and y >= list.y and y < list.y + list.h then
            local e = entries[list.top + (y - list.y)]
            if e and e.dir and e.name and not e.go then target = "/" .. fs.combine(dir, e.name) end
        end
        local done, last = 0, nil
        for _, from in ipairs(paths) do
            local to = fs.combine(target, fs.getName(from))
            if "/" .. fs.combine(from, "") == "/" .. fs.combine(to, "") or (target .. "/"):sub(1, #from + 1) == from .. "/" then
                last = "It's already there."
            elseif fs.exists(to) then
                last = fs.getName(from) .. " is already there."
            else
                local copy = fs.getDrive(from) ~= fs.getDrive(target)
                if try(copy and fs.copy or fs.move, from, to) then
                    done = done + 1
                    last = fs.getName(from) .. (copy and " copied to " or " moved to ") .. fs.getName(target) .. "."
                end
            end
        end
        load()
        if last then status.text = last end
        return
    end
    return onEvent(ev, a, x, y)
end

form.onKey = function(k)
    if k == keys.backspace then goBack() return true end
    if k == keys.delete then if binMode then purge() else delete() end return true end
    if k == keys.f5 then load() return true end
end
form.onShortcut = function(k)
    if binMode then return end
    if k == keys.c then setClip("copy") return true end
    if k == keys.x then setClip("cut") return true end
    if k == keys.v then paste() return true end
end
layout()
ui.run(form)
