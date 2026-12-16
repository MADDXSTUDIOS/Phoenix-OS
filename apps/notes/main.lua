-- Sticky Notes: little yellow notes that stay on your desktop. Each note is its own
-- frameless window (drag the orange strip to move it) and saves itself as you type
-- (in .notes in your home folder). Every note comes back when you sign in.
-- + makes another note, x closes this one, and the corner at the bottom right resizes
-- it (the size is kept, next to the note, in note-N.size). A note left empty is
-- deleted when closed.
--
-- Started with a note's file: shows that note. Started with nothing (or "::restore",
-- as the system does at sign-in): opens every note you've got, or a new one if there
-- are none (not at sign-in).
local ui = require("ui")
local t = term.current()
local form = ui.form(t, { bg = colors.yellow, fg = colors.black })
local arg = ...

local user = phoenix.user()
local DIR = "/usr/" .. user .. "/.notes"

local function allNotes()
    if not fs.isDir(DIR) then return {} end
    local out = {}
    for _, n in ipairs(fs.list(DIR)) do
        if n:match("%.txt$") then out[#out + 1] = fs.combine(DIR, n) end
    end
    table.sort(out)
    return out
end

local function newNotePath()
    if not fs.isDir(DIR) then fs.makeDir(DIR) end
    local n = 1
    while fs.exists(fs.combine(DIR, ("note-%d.txt"):format(n))) do n = n + 1 end
    return "/" .. fs.combine(DIR, ("note-%d.txt"):format(n))
end

-- Which note is this window? Open the rest in windows of their own.
local path
if type(arg) == "string" and arg:sub(1, 1) == "/" then
    path = arg
else
    local notes = allNotes()
    if #notes == 0 then
        if arg == "::restore" then return end
        path = newNotePath()
    else
        path = "/" .. notes[1]
        for i = 2, #notes do phoenix.launch("notes", "/" .. notes[i]) end
    end
end

local area, dirty
local sizePath = path:gsub("%.txt$", ".size")
local lastSize

-- the size it was left at
if fs.exists(sizePath) then
    local f = fs.open(sizePath, "r")
    local w, h = (f.readAll() or ""):match("(%d+)%s+(%d+)")
    f.close()
    if w then phoenix.window.setSize(tonumber(w), tonumber(h)) end
end
local function saveSize()
    local w, h = t.getSize()
    local s = w .. " " .. h
    if s == lastSize then return end
    lastSize = s
    if fs.exists(path) or dirty then
        local f = fs.open(sizePath, "w")
        if f then f.write(s) f.close() end
    end
end
local function save()
    if not dirty then return end
    local f = fs.open(path, "w")
    if f then
        f.write(area:getText():gsub("\n$", ""))
        f.close()
        dirty = false
    end
end

local function load()
    local text = ""
    if fs.exists(path) then
        local f = fs.open(path, "r")
        text = f.readAll() or ""
        f.close()
    else
        dirty = true
    end
    return text
end

local function title()
    local first = area and area.lines[1] or ""
    first = first:match("^%s*(.-)%s*$")
    phoenix.window.setTitle(first ~= "" and first or "Sticky note")
end

local function layout()
    local w, h = t.getSize()
    local text = area and area:getText() or load()
    form:clear()
    -- top strip: new note, delete this one
    form:add({
        x = 1, y = 1, w = w, h = 1, hit = function() return false end,
        draw = function(_, tt)
            tt.setCursorPos(1, 1)
            tt.setBackgroundColour(colors.orange)
            tt.write((" "):rep(w))
        end,
    })
    form:add(ui.button({ x = 1, y = 1, w = 3, text = "+", bg = colors.orange, fg = colors.white, focusable = false,
        onClick = function()
            save()
            phoenix.launch("notes", newNotePath())
        end }))
    form:add(ui.button({ x = w - 2, y = 1, w = 3, text = "\215", bg = colors.orange, fg = colors.white, focusable = false,
        onClick = function() form.done = true end }))
    area = form:add(ui.textarea({ x = 2, y = 2, w = w - 2, h = h - 1, lines = {}, bg = colors.yellow, fg = colors.black }))
    -- resize corner (the window manager does the dragging)
    form:add({
        x = w, y = h, w = 1, h = 1, hit = function() return false end,
        draw = function(_, tt)
            tt.setCursorPos(w, h)
            tt.setBackgroundColour(colors.yellow)
            tt.setTextColour(colors.orange)
            tt.write("\127")
        end,
    })
    area:setText(text)
    area.onChange = function()
        dirty = true
        title()
    end
    form:setFocus(area)
    title()
end

-- save a moment after typing (and every few seconds anyway)
local tick = os.startTimer(2)
form.onEvent = function(ev, id)
    if ev == "timer" and id == tick then
        save()
        tick = os.startTimer(2)
    end
end
form.onResize = function()
    layout()
    saveSize()
end
layout()
save()
lastSize = (function() local w, h = t.getSize() return w .. " " .. h end)()
ui.run(form)
save()
-- closed with nothing written in it: not worth keeping
if not area:getText():match("%S") then
    if fs.exists(path) then fs.delete(path) end
    if fs.exists(sizePath) then fs.delete(sizePath) end
end
