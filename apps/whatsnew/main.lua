-- What's new: shown to each user after Phoenix OS updates, from /system/whatsnew.txt
-- (shipped with every update). The file has a section per version ("## 0.3.4"),
-- newest first; lines starting with "- " are listed as points.
--
-- Opened by the system after an update with the version the user last saw: it shows
-- only the versions since then. Opened any other way, it shows the whole history.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local since = ... -- the version whose notes this user saw last, or nil for everything

-- "0.3.10" > "0.3.9": compare the numbers one by one
local function newer(a, b)
    local x, y = {}, {}
    for n in tostring(a):gmatch("%d+") do x[#x + 1] = tonumber(n) end
    for n in tostring(b):gmatch("%d+") do y[#y + 1] = tonumber(n) end
    for i = 1, math.max(#x, #y) do
        local p, q = x[i] or 0, y[i] or 0
        if p ~= q then return p > q end
    end
    return false
end

-- { { version = "0.3.4", lines = { ... } }, ... }, newest first
local function sections()
    local text = phoenix.whatsnew() or ""
    local out, cur = {}, nil
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        local v = line:match("^##%s*(%S+)")
        if v then
            cur = { version = v, lines = {} }
            out[#out + 1] = cur
        elseif cur and not line:match("^#") then
            cur.lines[#cur.lines + 1] = line
        end
    end
    return out
end

local function pick()
    local all = sections()
    if type(since) ~= "string" then return all, false end
    local keep = {}
    for _, s in ipairs(all) do if newer(s.version, since) then keep[#keep + 1] = s end end
    if #keep == 0 and all[1] then keep[1] = all[1] end
    return keep, true
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    local list, justUpdated = pick()
    phoenix.window.setTitle("What's new")
    local title = #list == 1 and ("Phoenix OS " .. list[1].version)
        or (justUpdated and ("New since " .. since) or "Phoenix OS: every version")
    -- each version gets a heading (when there's more than one), then its points,
    -- word-wrapped and indented under the text
    local out = {}
    for n, s in ipairs(list) do
        if #list > 1 then
            if n > 1 then out[#out + 1] = "" end
            out[#out + 1] = " Phoenix OS " .. s.version
            out[#out + 1] = " " .. ("\140"):rep(#("Phoenix OS " .. s.version))
        end
        for _, line in ipairs(s.lines) do
            local point = line:match("^%-%s+(.*)")
            if point then
                for i, part in ipairs(ui.wrap(point, w - 5)) do out[#out + 1] = (i == 1 and " \7 " or "   ") .. part end
            elseif line:match("%S") then
                for _, part in ipairs(ui.wrap(line, w - 3)) do out[#out + 1] = " " .. part end
            end
        end
    end
    if #out == 0 then out = { " No notes for this version." } end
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
