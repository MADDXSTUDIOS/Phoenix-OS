-- Add Program: install a program from Pastebin or a web link, or remove one.
-- Installed programs live in /opt and show up under Start > Programs.
local ui = require("ui")
local installer = require("installer")
local t = term.current()
local _, admin = phoenix.user()
local form = ui.form(t)
local source, name, desktop, list, status
local installed = {}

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
    if not admin then say("Only administrators can add programs.", colors.red) return end
    say("Downloading...", colors.gray)
    form:draw()
    local id, err, why = installer.install(source.value, name.value, { desktop = desktop.value })
    if not id and why == "exists" then
        if ui.message(t, "Add Program", err .. ". Replace it?", { "Replace", "Cancel" }) ~= 1 then
            say("Nothing changed.")
            return
        end
        id, err = installer.install(source.value, name.value, { desktop = desktop.value, replace = true })
    end
    if id then
        say("Installed. It's in Start > Programs.", colors.green)
        source.value, name.value = "", ""
        refresh()
    else
        say(err, colors.red)
    end
end

local function remove()
    local app = installed[list.sel]
    if not app then return end
    if not admin then say("Only administrators can remove programs.", colors.red) return end
    if ui.message(t, "Remove program", "Remove " .. app.name .. "? Its files in /opt/" .. app.id .. " are deleted.", { "Remove", "Cancel" }) == 1 then
        local ok, err = installer.uninstall(app.id)
        say(ok and ("Removed " .. app.name .. ".") or err, ok and colors.gray or colors.red)
        refresh()
    end
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    form:add(ui.label({ x = 2, y = 1, text = "Pastebin code or link" }))
    source = form:add(ui.input({ x = 2, y = 2, w = w - 2, placeholder = "e.g. n6T2tgzu" }))
    form:add(ui.label({ x = 2, y = 4, text = "Name" }))
    name = form:add(ui.input({ x = 2, y = 5, w = w - 13, placeholder = "My Program", onEnter = add }))
    form:add(ui.button({ x = w - 8, y = 5, text = " Add ", onClick = add, disabled = not admin }))
    desktop = form:add(ui.checkbox({ x = 2, y = 7, text = "Put an icon on the desktop", value = false }))
    form:add(ui.label({ x = 2, y = 9, text = "Installed programs" }))
    list = form:add(ui.list({ x = 2, y = 10, w = w - 13, h = math.max(1, h - 11), onOpen = function()
        local app = installed[list.sel]
        if app then phoenix.launch(app.id) end
    end }))
    form:add(ui.button({ x = w - 9, y = 10, text = "Remove", onClick = remove, disabled = not admin }))
    status = form:add(ui.label({ x = 2, y = h, w = w - 2, text = "", fg = colors.gray }))
    if not admin then say("Sign in as an administrator to add or remove programs.") end
    form:setFocus(source)
    refresh()
end

form.onResize = layout
layout()
ui.run(form)
