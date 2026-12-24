-- Add Program: install a program from Pastebin or a web link, or remove one.
-- Installed programs live in /opt and show up under Start > Programs.
local ui = require("ui")
local installer = require("installer")
local icons = require("icons")
local t = term.current()
local form = ui.form(t)
local source, name, desktop, list, status, argsBox
local installed = {}
local iconChoice = 1 -- 1 = letter tile, then the built-in set
local isGame = false -- Program or Game: which part of the Start menu it goes in

local function refresh()
    installed = installer.list()
    local items = {}
    for _, app in ipairs(installed) do items[#items + 1] = " " .. app.name end
    if #items == 0 then items = { { text = " (nothing installed yet)", fg = colors.gray } } end
    list:setItems(items)
end

local function say(text, colour)
    status.text = text
    status.fg = colour or colors.gray
end

local function add()
    -- a floppy disk in a drive: this computer or the floppy?
    local floppy
    local disks = installer.floppies()
    if #disks > 0 then
        local d = disks[1]
        local pick = ui.message(t, "Add Program", "Put " .. (name.value ~= "" and name.value or "it") .. " on this computer, or on the floppy disk"
            .. (d.label and (' "' .. d.label .. '"') or "") .. "?", { "This computer", "Floppy disk", "Cancel" })
        if pick == 3 or not pick then say("Nothing changed.") return end
        if pick == 2 then floppy = d end
    end
    say("Downloading...", colors.gray)
    form:draw()
    local iconId = iconChoice > 1 and icons.set[iconChoice - 1].id or nil
    local group = isGame and "Games" or nil
    local id, err, why = installer.install(source.value, name.value, { desktop = desktop.value, icon = iconId, group = group, args = argsBox.value, floppy = floppy })
    if not id and why == "exists" then
        if ui.message(t, "Add Program", err .. ". Replace it?", { "Replace", "Cancel" }) ~= 1 then
            say("Nothing changed.")
            return
        end
        id, err = installer.install(source.value, name.value, { desktop = desktop.value, icon = iconId, group = group, args = argsBox.value, floppy = floppy, replace = true })
    end
    if id then
        say("Installed. It's in Start > " .. (isGame and "Games" or "Programs") .. ".", colors.green)
        source.value, name.value, argsBox.value = "", "", ""
        refresh()
    else
        say(err, colors.red)
    end
end

local function remove()
    local app = installed[list.sel]
    if not app then return end
    if ui.message(t, "Remove program", "Remove " .. app.name .. "? Its files in /opt/" .. app.id .. " are deleted.", { "Remove", "Cancel" }) == 1 then
        local ok, err = installer.uninstall(app.id)
        say(ok and ("Removed " .. app.name .. ".") or err, ok and colors.gray or colors.red)
        refresh()
    end
end

local layout
function layout()
    local w, h = t.getSize()
    -- what's been typed so far survives the window being resized
    local keepSource, keepName = source and source.value or "", name and name.value or ""
    local keepArgs = argsBox and argsBox.value or ""
    form:clear()
    form:add(ui.label({ x = 2, y = 1, text = "Pastebin code, link or a file" }))
    source = form:add(ui.input({ x = 2, y = 2, w = w - 12, placeholder = "e.g. n6T2tgzu" }))
    -- or a program already on this computer
    form:add(ui.button({ x = w - 9, y = 2, text = "Browse", focusable = false, onClick = function()
        local p = ui.fileDialog(t, { mode = "open", title = "Add a program from a file", ext = "lua", remember = "addprog" })
        if not p then return end
        source:set(p)
        if name.value == "" then
            local n = fs.getName(p):gsub("%.lua$", "")
            name:set((n:gsub("^%l", string.upper)))
        end
        form:setFocus(name)
    end }))
    form:add(ui.label({ x = 2, y = 4, text = "Name" }))
    name = form:add(ui.input({ x = 2, y = 5, w = w - 13, placeholder = "My Program", onEnter = add }))
    form:add(ui.button({ x = w - 8, y = 5, text = " Add ", onClick = add}))
    -- Icon: step through the letter tile and the built-in set with the arrows
    form:add(ui.label({ x = 2, y = 7, text = "Icon" }))
    local preview = { x = 11, y = 7 }
    function preview:hit() return false end
    function preview:draw()
        local small, label
        if iconChoice == 1 then
            small = icons.letter(name and name.value ~= "" and name.value or "?")
            label = "Letter"
        else
            small, label = icons.set[iconChoice - 1].icon, icons.set[iconChoice - 1].name
        end
        for r, part in ipairs(small) do
            t.setCursorPos(self.x, self.y + r - 1)
            t.blit(part[1], part[2]:gsub("_", "0"), part[3]:gsub("_", "0"))
        end
        t.setCursorPos(self.x + 9, self.y)
        t.setBackgroundColour(colors.white)
        t.setTextColour(colors.gray)
        t.write((label .. "          "):sub(1, 10))
    end
    local count = #icons.set + 1
    form:add(ui.button({ x = 7, y = 7, text = "<", onClick = function() iconChoice = (iconChoice - 2) % count + 1 end }))
    form:add(ui.button({ x = 16, y = 7, text = ">", onClick = function() iconChoice = iconChoice % count + 1 end }))
    form:add(preview)
    desktop = form:add(ui.checkbox({ x = 2, y = 10, text = "On the desktop", value = desktop and desktop.value or false }))
    -- tap to switch between Program and Game
    form:add(ui.button({ x = 22, y = 10, text = "Type: " .. (isGame and "Game" or "Program"), onClick = function()
        isGame = not isGame
        local keep = { source.value, name.value }
        layout()
        source:set(keep[1]) name:set(keep[2])
    end }))
    -- for command-line programs: what to type after its name
    form:add(ui.label({ x = 2, y = 11, text = "Arguments" }))
    argsBox = form:add(ui.input({ x = 12, y = 11, w = w - 13, placeholder = "optional, e.g. get abc123", onEnter = add }))
    form:add(ui.label({ x = 2, y = 12, text = "Installed programs" }))
    list = form:add(ui.list({ x = 2, y = 13, w = w - 13, h = math.max(1, h - 14), onOpen = function()
        local app = installed[list.sel]
        if app then phoenix.launch(app.id) end
    end }))
    form:add(ui.button({ x = w - 9, y = 13, text = "Remove", onClick = remove}))
    status = form:add(ui.label({ x = 2, y = h, w = w - 2, text = "", fg = colors.gray }))
    if not phoenix.isAdmin() then say("Adding or removing needs an administrator's password.") end
    if keepSource ~= "" then source:set(keepSource) end
    if keepName ~= "" then name:set(keepName) end
    if keepArgs ~= "" then argsBox:set(keepArgs) end
    form:setFocus(source)
    refresh()
end

form.onResize = layout
layout()
ui.run(form)
