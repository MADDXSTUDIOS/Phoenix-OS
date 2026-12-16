-- Paint: a really simple picture editor. Pick a colour along the bottom, then draw.
-- Pen draws, Fill floods an area, Rubber rubs out (so does the right mouse button).
-- The background starts white: Picture > Background colour (or right-clicking a
-- colour) changes it.
-- Pictures are saved as .nfp files, the same as CraftOS's own paint program.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local path = ...

local pixels = {}          -- [y][x] = colour hex digit; nothing = blank
local colour = colors.black
local background = "0"     -- what blank parts of the picture show as (white to start)
local pickingBackground = false -- Picture > Background colour: the next palette tap sets it
local tool = "pen"         -- pen | fill | rubber
local changed = false
local canvas, drawing      -- the canvas widget; which button is held down on it
local HEX = "0123456789abcdef"

local function hexOf(c) return colors.toBlit(c) end

------------------------------------------------------------------ files
local function title()
    local name = path and fs.getName(path) or "Untitled"
    phoenix.window.setTitle((changed and "*" or "") .. name .. " - Paint")
end

local function resolve(p)
    if p:sub(1, 1) ~= "/" then p = shell.resolve(p) end
    p = "/" .. fs.combine(p, "")
    if not p:match("%.nfp$") then p = p .. ".nfp" end
    return p
end

local function load(p)
    local f = fs.open(p, "r")
    if not f then ui.message(t, "Paint", "Couldn't open " .. p .. ".") return false end
    pixels, background = {}, "0"
    local y = 0
    for line in ((f.readAll() or "") .. "\n"):gmatch("(.-)\r?\n") do
        y = y + 1
        pixels[y] = {}
        for x = 1, #line do
            local ch = line:sub(x, x):lower()
            if HEX:find(ch, 1, true) then pixels[y][x] = ch end
        end
    end
    f.close()
    path, changed = p, false
    title()
    return true
end

-- The Save box for pictures (.nfp added for you; it asks before replacing a file).
local function askSave()
    return ui.fileDialog(t, {
        mode = "save", title = "Save picture", ext = "nfp", remember = "paint",
        name = path and fs.getName(path):gsub("%.nfp$", "") or "picture",
        dir = path and ("/" .. fs.getDir(path)) or nil,
    })
end

local function save(p)
    p = p or path
    if not p then
        p = askSave()
        if not p then return false end
    end
    if not fs.isDir(fs.getDir(p)) then fs.makeDir(fs.getDir(p)) end
    local rows, last = {}, 0
    for y in pairs(pixels) do if y > last then last = y end end
    if background ~= "0" then
        -- a coloured background fills the whole canvas, not just where something's drawn
        last = math.max(last, canvas.h)
        for y = 1, last do
            pixels[y] = pixels[y] or {}
        end
    end
    for y = 1, last do
        local row, line = pixels[y] or {}, {}
        local maxX = background ~= "0" and canvas.w or 0
        for x in pairs(row) do if x > maxX then maxX = x end end
        -- blank parts are saved in the background colour (or left blank if it's white)
        for x = 1, maxX do line[x] = row[x] or (background == "0" and " " or background) end
        rows[y] = table.concat(line)
    end
    local f, err = fs.open(p, "w")
    if not f then ui.message(t, "Paint", "Couldn't save: " .. tostring(err)) return false end
    f.write(table.concat(rows, "\n"))
    f.close()
    path, changed = p, false
    title()
    return true
end

-- Changes not saved yet: ask first. True means carry on.
local function okToLose()
    if not changed then return true end
    local r = ui.message(t, "Paint", "Save your changes to " .. (path and fs.getName(path) or "this picture") .. "?",
        { "Save", "Don't save", "Cancel" })
    if r == 1 then return save() end
    return r == 2
end

local function new()
    if not okToLose() then return end
    pixels, path, changed, background = {}, nil, false, "0"
    title()
end

local function open()
    if not okToLose() then return end
    local p = ui.fileDialog(t, { mode = "open", title = "Open picture", ext = "nfp", remember = "paint",
        dir = path and ("/" .. fs.getDir(path)) or nil })
    if p then load(p) end
end

------------------------------------------------------------------ drawing
local function set(x, y, c)
    pixels[y] = pixels[y] or {}
    if pixels[y][x] ~= c then
        pixels[y][x] = c
        changed = true
    end
end

local function fill(x, y, c)
    local row = pixels[y] or {}
    local from = row[x]
    if from == c then return end
    local w, h = canvas.w, canvas.h
    local stack, n = { { x, y } }, 0
    while #stack > 0 and n < 20000 do
        local p = table.remove(stack)
        local px, py = p[1], p[2]
        if px >= 1 and py >= 1 and px <= w and py <= h and (pixels[py] or {})[px] == from then
            set(px, py, c)
            n = n + 1
            stack[#stack + 1] = { px + 1, py }
            stack[#stack + 1] = { px - 1, py }
            stack[#stack + 1] = { px, py + 1 }
            stack[#stack + 1] = { px, py - 1 }
        end
    end
end

local function paintAt(button, x, y)
    local cx, cy = x - canvas.x + 1, y - canvas.y + 1
    if cx < 1 or cy < 1 or cx > canvas.w or cy > canvas.h then return end
    if button == 2 or tool == "rubber" then
        set(cx, cy, nil)
    elseif tool == "fill" then
        fill(cx, cy, hexOf(colour))
    else
        set(cx, cy, hexOf(colour))
    end
    title()
end

------------------------------------------------------------------ layout
local TOOLS = { { "pen", "Pen" }, { "fill", "Fill" }, { "rubber", "Rubber" } }

local function layout()
    local w, h = t.getSize()
    form:clear()
    canvas = form:add({
        x = 1, y = 2, w = w, h = h - 2,
        hit = function(self, x, y) return x >= self.x and x < self.x + self.w and y >= self.y and y < self.y + self.h end,
        click = function(self, button, x, y)
            drawing = button
            paintAt(button, x, y)
        end,
        draw = function(self, tt)
            for y = 1, self.h do
                local row = pixels[y] or {}
                local line = {}
                for x = 1, self.w do line[x] = row[x] or background end
                local bg = table.concat(line)
                tt.setCursorPos(self.x, self.y + y - 1)
                tt.blit((" "):rep(self.w), bg, bg)
            end
        end,
    })
    -- the toolbar along the bottom: tools, then the 16 colours
    local x = 1
    for _, tl in ipairs(TOOLS) do
        local id = tl[1]
        local btn = form:add(ui.button({ x = x, y = h, text = " " .. tl[2] .. " ", focusable = false, onClick = function() tool = id end }))
        btn.draw = function(self, tt)
            tt.setCursorPos(self.x, self.y)
            tt.setBackgroundColour(tool == id and colors.blue or colors.lightGray)
            tt.setTextColour(tool == id and colors.white or colors.black)
            tt.write(self.text)
        end
        x = x + #tl[2] + 2
    end
    local sw = (w - x - 2) >= 32 and 2 or 1 -- swatch width
    local px = w - 16 * sw + 1
    form:add({
        x = x, y = h, w = px - x, h = 1, hit = function() return false end,
        draw = function(self, tt)
            tt.setCursorPos(self.x, self.y)
            tt.setBackgroundColour(colors.lightGray)
            tt.write((" "):rep(self.w))
            -- the colour in use, on the background colour, just left of the palette
            tt.setCursorPos(px - 5, self.y)
            tt.blit(" \143\143 ", hexOf(colour):rep(4), background:rep(4))
        end,
    })
    for i = 0, 15 do
        local c = 2 ^ i
        form:add({
            x = px + i * sw, y = h, w = sw, h = 1,
            hit = function(self, mx, my) return my == self.y and mx >= self.x and mx < self.x + self.w end,
            click = function(_, button)
                if pickingBackground or button == 2 then
                    pickingBackground = false
                    if background ~= hexOf(c) then background, changed = hexOf(c), true title() end
                    return
                end
                colour = c
                if tool == "rubber" then tool = "pen" end
            end,
            draw = function(self, tt)
                tt.setCursorPos(self.x, self.y)
                tt.setBackgroundColour(c)
                tt.setTextColour(c == colors.white and colors.black or colors.white)
                tt.write(colour == c and ("\7" .. (" "):rep(sw - 1)) or (" "):rep(sw))
            end,
        })
    end
    form:add(ui.menubar({ x = 1, y = 1, w = w, menus = {
        { "File", {
            { "New", new, key = "Ctrl+N" },
            { "Open...", open, key = "Ctrl+O" },
            { "Save", function() save() end, key = "Ctrl+S" },
            { "Save as...", function()
                local p = askSave()
                if p then save(p) end
            end },
            { "-" },
            { "Close", function() if okToLose() then form.done = true end end },
        } },
        { "Picture", {
            { "Background colour", function() pickingBackground = true end },
            { "Clear", function()
                if ui.message(t, "Paint", "Clear the whole picture?", { "Clear", "Cancel" }) == 1 then
                    pixels, changed = {}, true
                    title()
                end
            end },
        } },
    } }))
    -- while picking a background, say so on the menu bar
    form:add({
        x = 1, y = 1, w = w, h = 1, hit = function() return false end,
        draw = function(_, tt)
            if not pickingBackground then return end
            local hint = "Tap a colour for the background "
            tt.setCursorPos(math.max(16, w - #hint + 1), 1)
            tt.setBackgroundColour(colors.lightGray)
            tt.setTextColour(colors.blue)
            tt.write(ui.fit(hint, w - 15))
        end,
    })
end

-- dragging with a button held keeps drawing (fill only fills once)
form.onEvent = function(ev, a, b, c)
    if ev == "mouse_drag" and drawing and canvas and tool ~= "fill" then
        paintAt(a, b, c)
    elseif ev == "mouse_up" then
        drawing = nil
    end
end
form.onShortcut = function(k)
    if k == keys.s then save() return true end
    if k == keys.o then open() return true end
    if k == keys.n then new() return true end
end
form.onResize = layout

layout()
if path and fs.exists(resolve(path)) then load(resolve(path)) else path = nil title() end
ui.run(form)
