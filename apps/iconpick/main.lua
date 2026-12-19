-- Change icon: pick a built-in icon (or the letter tile) for a program added with
-- Add Program or Ember Store. Started with the program's id.
local ui = require("ui")
local icons = require("icons")
local installer = require("installer")
local t = term.current()
local id = ...
local form = ui.form(t)

local cfg = {}
local f = id and fs.open("/opt/" .. id .. "/app.cfg", "r")
if f then
    cfg = textutils.unserialize(f.readAll() or "") or {}
    f.close()
end
local name = cfg.name or tostring(id)
phoenix.window.setTitle("Icon for " .. name)

-- the choices: the letter tile first, then the set
local choices = {}
local small, big = icons.letter(name)
choices[1] = { id = "letter", name = "Letter", icon = small, iconBig = big }
for _, ic in ipairs(icons.set) do choices[#choices + 1] = { id = ic.id, name = ic.name, icon = ic.icon, iconBig = ic.iconBig } end

local CELL_W, CELL_H = 9, 4
local useBig = false -- the bigger pictures, when the window has room for them
local grid = { x = 1, y = 2, spots = {} }
function grid:hit(x, y) return y >= self.y end
function grid:draw()
    local w, h = t.getSize()
    local per = math.max(1, math.floor((w - 1) / CELL_W))
    useBig = math.ceil(#choices / per) * 5 <= h - self.y + 1
    CELL_H = useBig and 5 or 4
    self.spots = {}
    for i, c in ipairs(choices) do
        local col, row = (i - 1) % per, math.floor((i - 1) / per)
        local x, y = 2 + col * CELL_W, self.y + row * CELL_H
        local pic = useBig and c.iconBig or c.icon
        for r, part in ipairs(pic) do
            t.setCursorPos(x + (useBig and 1 or 2), y + r - 1)
            t.blit(part[1], part[2]:gsub("_", "0"), part[3]:gsub("_", "0"))
        end
        t.setCursorPos(x, y + #pic)
        t.setBackgroundColour(colors.white)
        t.setTextColour(colors.gray)
        local label = c.name:sub(1, CELL_W - 1)
        t.write((" "):rep(math.floor((CELL_W - 1 - #label) / 2)) .. label)
        self.spots[#self.spots + 1] = { x = x, y = y, choice = c }
    end
end
function grid:click(_, x, y)
    for _, s in ipairs(self.spots) do
        if x >= s.x and x < s.x + CELL_W and y >= s.y and y < s.y + CELL_H - 1 then
            local ok, err = installer.setIcon(id, s.choice.id)
            if ok then form.done = true else ui.message(t, "Change icon", tostring(err)) end
            return
        end
    end
end

local function layout()
    local w = t.getSize()
    form:clear()
    form:add(ui.label({ x = 2, y = 1, w = w - 2, text = "Tap an icon for " .. name .. ":", fg = colors.gray }))
    form:add(grid)
end
form.onResize = layout
layout()
ui.run(form)
