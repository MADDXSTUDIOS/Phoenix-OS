-- Editor: create and edit text files.
-- File menu: New, Open, Save, Save As, Close. Ctrl+N / Ctrl+O / Ctrl+S work too.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local path = ... -- the file being edited, or nil for a new, unsaved one
local dirty = false
local area, status, bar

local function name() return path and fs.getName(path) or "Untitled" end

-- Phoenix's own files: editing them can break the system, and updates or Repair put them back.
local function isSystem(p)
    return p ~= nil and (p == "/startup.lua" or p:match("^/startup/") or p:match("^/system/")
        or p:match("^/lib/") or p:match("^/apps/")) ~= nil
end

local function refreshTitle()
    phoenix.window.setTitle((dirty and "*" or "") .. name() .. " - Editor")
end

local function setPath(p)
    path = p and ("/" .. fs.combine(p, "")) or nil
end

local function load(p)
    local f = fs.open(p, "r")
    if not f then return false, "Couldn't open " .. p end
    area:setText(f.readAll() or "")
    f.close()
    return true
end

-- Ask where to save, with the Save box (it asks before replacing a file).
local function askPath(title)
    return ui.fileDialog(t, {
        mode = "save", title = title, remember = "editor",
        name = path and fs.getName(path) or (name() .. ".txt"),
        dir = path and ("/" .. fs.getDir(path)) or nil,
    })
end

local function save(as)
    local p = path
    if as or not p then
        p = askPath(as and "Save as" or "Save")
        if not p then return false end
    end
    local f, err = fs.open(p, "w")
    if not f then
        ui.message(t, "Save", err or ("Couldn't save " .. p))
        return false
    end
    f.write(area:getText())
    f.close()
    setPath(p)
    dirty = false
    refreshTitle()
    return true
end

-- Before throwing work away: true means go ahead.
local function okToDiscard()
    if not dirty then return true end
    local a = ui.message(t, "Editor", "Save changes to " .. name() .. "?", { "Save", "Don't save", "Cancel" })
    if a == 1 then return save(false) end
    return a == 2
end

local function new()
    if not okToDiscard() then return end
    area:setText("")
    setPath(nil)
    dirty = false
    refreshTitle()
end

local function open()
    if not okToDiscard() then return end
    local p = ui.fileDialog(t, { mode = "open", title = "Open", remember = "editor",
        dir = path and ("/" .. fs.getDir(path)) or nil })
    if not p then return end
    local ok, err = load(p)
    if not ok then ui.message(t, "Open", err) return end
    setPath(p)
    dirty = false
    refreshTitle()
end

local function close()
    if okToDiscard() then form.done = true end
end

local function layout()
    local w, h = t.getSize()
    local keep = area
    form:clear()
    area = form:add(ui.textarea({ x = 1, y = 2, w = w, h = h - 2, onChange = function()
        if not dirty then dirty = true refreshTitle() end
    end }))
    if keep then area.lines, area.cx, area.cy, area.sx, area.sy = keep.lines, keep.cx, keep.cy, keep.sx, keep.sy end
    status = form:add({
        x = 1, y = h, w = w, h = 1, hit = function() return false end,
        draw = function(self, tt)
            local pos = ("Ln %d, Col %d"):format(area.cy, area.cx)
            local left = " " .. (path or "Untitled (not saved yet)") .. (dirty and "  (unsaved)" or "")
            local warn = isSystem(path)
            if warn then left = " System file: edits can break Phoenix OS, and updates may undo them" end
            tt.setCursorPos(1, h)
            tt.setBackgroundColor(warn and colors.orange or colors.lightGray)
            tt.setTextColor(warn and colors.white or colors.gray)
            tt.write(ui.fit(left:sub(1, w - #pos - 2), w - #pos - 1) .. pos .. " ")
        end,
    })
    bar = form:add(ui.menubar({ x = 1, y = 1, w = w, menus = {
        { "File", {
            { "New", new, key = "Ctrl+N" },
            { "Open...", open, key = "Ctrl+O" },
            { "Save", function() save(false) end, key = "Ctrl+S" },
            { "Save as...", function() save(true) end },
            { "-" },
            { "Close", close },
        } },
    } }))
    form:setFocus(area)
end

form.onShortcut = function(k)
    if k == keys.s then save(false) return true end
    if k == keys.o then open() return true end
    if k == keys.n then new() return true end
end
form.onResize = layout

layout()
if path then
    if not path:match("^/") then path = shell.resolve(path) end
    setPath(path)
    if fs.exists(path) and not fs.isDir(path) then
        local ok, err = load(path)
        if not ok then ui.message(t, "Editor", err) end
    end
    -- a path that doesn't exist yet is a new file that will be saved there
end
refreshTitle()
ui.run(form)
