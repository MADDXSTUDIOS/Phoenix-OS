-- What's new: shown once to each user after Phoenix OS updates, from
-- /system/whatsnew.txt (shipped with every update). Lines starting with "- " are
-- listed as points; "# id = ..." marks which notes these are and isn't shown.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)

local function read()
    local f = fs.open("/system/whatsnew.txt", "r")
    if not f then return "Phoenix OS", { "No notes for this version." } end
    local title, lines = nil, {}
    for line in (f.readAll() or ""):gmatch("[^\n]*") do
        if not line:match("^#") then
            if not title and line:match("%S") then title = line
            elseif title then lines[#lines + 1] = line end
        end
    end
    f.close()
    return title or "Phoenix OS", lines
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    local title, lines = read()
    phoenix.window.setTitle("What's new")
    -- word-wrap each point, indenting its continuation lines under the text
    local out = {}
    for _, line in ipairs(lines) do
        local point = line:match("^%-%s+(.*)")
        if point then
            for i, part in ipairs(ui.wrap(point, w - 5)) do out[#out + 1] = (i == 1 and " \7 " or "   ") .. part end
        else
            for _, part in ipairs(ui.wrap(line, w - 3)) do out[#out + 1] = " " .. part end
        end
    end
    form.paint = function()
        t.setBackgroundColour(colors.orange)
        t.setTextColour(colors.white)
        t.setCursorPos(1, 1)
        t.write((" "):rep(w))
        t.setCursorPos(2, 1)
        t.write(title:sub(1, w - 2))
    end
    form:add(ui.textarea({ x = 1, y = 3, w = w, h = h - 4, lines = out, readonly = true }))
    form:add(ui.button({ x = w - 7, y = h, text = " OK ", bg = colors.blue, fg = colors.white, onClick = function() form.done = true end }))
end

form.onResize = layout
layout()
ui.run(form)
