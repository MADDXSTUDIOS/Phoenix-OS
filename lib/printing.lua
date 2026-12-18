-- Printing for apps. A CC printer prints pages 25 characters wide and 21 lines tall,
-- in one colour (the dye in the printer). This lays text out into those pages, asks
-- which printer and how many copies, and hands the pages to Phoenix's print queue.
--
--   local printing = require("printing")
--   printing.text(term.current(), "notes.txt", text)    -- the Print box, then queued
--   local pages = printing.layout(text)                 -- just the pages
--   printing.dialog(term.current(), "My page", pages)   -- the Print box for pages you made
local ui = require("ui")
local P = { WIDTH = 25, HEIGHT = 21 }

-- Text into pages: lines are word-wrapped to the page width (long words are split),
-- blank lines kept, tabs become spaces. A line of form feed ("\f") starts a new page.
function P.layout(text)
    local lines = {}
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\t", "    ")
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line == "\f" then
            while #lines % P.HEIGHT ~= 0 do lines[#lines + 1] = "" end
        elseif line:match("^%s*$") then
            lines[#lines + 1] = ""
        else
            local indent = line:match("^( *)")
            if #indent > 8 then indent = indent:sub(1, 8) end
            for _, l in ipairs(ui.wrap(line:sub(#line:match("^( *)") + 1), P.WIDTH - #indent)) do
                while #l > P.WIDTH - #indent do
                    lines[#lines + 1] = indent .. l:sub(1, P.WIDTH - #indent)
                    l = l:sub(P.WIDTH - #indent + 1)
                end
                lines[#lines + 1] = indent .. l
            end
        end
    end
    while #lines > 0 and lines[#lines] == "" do lines[#lines] = nil end
    local pages = {}
    for i = 1, math.max(1, #lines), P.HEIGHT do
        local page = {}
        for j = i, math.min(i + P.HEIGHT - 1, #lines) do page[#page + 1] = lines[j] end
        pages[#pages + 1] = page
    end
    return pages
end

-- The printer this person used last, if it's still there.
local function lastPrinter(list)
    local want = phoenix.settings.get("print.printer")
    for i, pr in ipairs(list) do if pr.name == want then return i end end
    return 1
end

-- The Print box. Returns the job's number once it's queued, or nil if cancelled.
function P.dialog(t, title, pages)
    title = tostring(title or "Document")
    local list = phoenix.printing.printers()
    if #list == 0 then
        ui.message(t, "Print", "No printer is connected. Put a printer next to this computer (or connect one with a wired modem), then try again.")
        return nil
    end
    local pick, copies = lastPrinter(list), 1
    local W, H = t.getSize()
    local w, h = math.min(W, 40), math.min(H, 13)
    local x, y = math.floor((W - w) / 2) + 1, math.max(1, math.floor((H - h) / 2) + 1)
    local form = ui.form(t, { noClear = true, bg = colors.white })
    form.paint = function()
        t.setBackgroundColour(colors.blue)
        t.setTextColour(colors.white)
        t.setCursorPos(x, y)
        t.write((" Print: " .. title .. (" "):rep(w)):sub(1, w))
        t.setBackgroundColour(colors.white)
        for i = 1, h - 1 do
            t.setCursorPos(x, y + i)
            t.write((" "):rep(w))
        end
    end
    local function at(dx, dy, text, fg)
        return form:add(ui.label({ x = x + dx, y = y + dy, text = text, fg = fg or colors.black, bg = colors.white }))
    end
    at(2, 2, "Printer", colors.gray)
    local nameLbl = at(13, 2, "")
    local levels = at(13, 3, "", colors.gray)
    at(2, 5, "Copies", colors.gray)
    local copiesLbl = at(17, 5, "")
    local sheets = at(2, 7, "", colors.gray)
    local warn = at(2, 8, "", colors.orange)
    local function refresh()
        list = phoenix.printing.printers()
        if pick > #list then pick = 1 end
        local pr = list[pick]
        local need = #pages * copies
        nameLbl.text = pr and pr.label or "Not connected"
        levels.text = pr and ("Paper " .. pr.paper .. "   Ink " .. pr.ink) or ""
        copiesLbl.text = tostring(copies)
        sheets.text = #pages .. (#pages == 1 and " page" or " pages") .. (copies > 1 and (" x " .. copies .. " = " .. need .. " sheets") or "")
        warn.text = ""
        if pr and pr.paper < need then warn.text = "Not enough paper: it'll wait for more"
        elseif pr and pr.ink < need then warn.text = "Low on ink: it'll wait for more" end
    end
    if #list > 1 then
        form:add(ui.button({ x = x + w - 12, y = y + 2, w = 10, text = "Change", focusable = false, onClick = function()
            pick = pick % #list + 1
            refresh()
        end }))
    end
    form:add(ui.button({ x = x + 13, y = y + 5, w = 3, text = "-", focusable = false, onClick = function() copies = math.max(1, copies - 1) refresh() end }))
    form:add(ui.button({ x = x + 20, y = y + 5, w = 3, text = "+", focusable = false, onClick = function() copies = math.min(99, copies + 1) refresh() end }))
    local msg = at(2, h - 3, "", colors.red)
    local printBtn = form:add(ui.button({ x = x + w - 21, y = y + h - 2, w = 9, text = "Print", bg = colors.blue, fg = colors.white, onClick = function()
        local pr = list[pick]
        local id, err = phoenix.printing.submit({ printer = pr and pr.name, title = title, pages = pages, copies = copies })
        if not id then msg.text = err or "Couldn't print" return end
        phoenix.settings.set("print.printer", pr.name)
        form.result = id
        form.done = true
    end }))
    form:add(ui.button({ x = x + w - 11, y = y + h - 2, w = 10, text = "Cancel", onClick = function() form.done = true end }))
    form.onKey = function(k)
        if k == keys.enter then printBtn.onClick() return true end
        return false
    end
    form:setFocus(printBtn)
    refresh()
    return ui.run(form)
end

-- Lay out some text and show the Print box for it.
function P.text(t, title, text)
    return P.dialog(t, title, P.layout(text))
end

return P
