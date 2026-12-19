-- Print queue: what's printing or waiting to, and why it's stuck if it is.
-- Opened from the printer icon by the clock (it's there while anything's queued).
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local list, ids, status

local function refresh()
    local keep = ids and ids[list.sel]
    local items = {}
    ids = {}
    for _, j in ipairs(phoenix.printing.jobs()) do
        local stuck = not j.status:match("^Printing") and j.status ~= "Waiting"
        items[#items + 1] = { text = (" %-16s %s"):format(j.title:sub(1, 16), j.status), fg = stuck and colors.red or nil }
        items[#items + 1] = { text = ("   %s, %s  %d/%d"):format(j.user, j.printerLabel, j.done, j.total), fg = colors.gray }
        ids[#ids + 1] = j.id
        ids[#ids + 1] = j.id
    end
    list:setItems(items, true)
    list.sel = 0
    for i, id in ipairs(ids) do if id == keep and list.sel == 0 then list.sel = i end end
    status.text = #items == 0 and "Nothing to print" or ((#items / 2) .. " waiting")
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    form:add(ui.label({ x = 1, y = 1, w = w, text = " Document         Status", fg = colors.white, bg = colors.gray }))
    list = form:add(ui.list({ x = 1, y = 2, w = w, h = h - 3 }))
    status = form:add(ui.label({ x = 2, y = h, w = w - 12, text = "", fg = colors.gray }))
    form:add(ui.button({ x = w - 9, y = h, w = 9, text = "Cancel", bg = colors.red, fg = colors.white, onClick = function()
        local id = ids[list.sel]
        if not id then return end
        local ok, err = phoenix.printing.cancel(id)
        if not ok then ui.message(t, "Print queue", err) end
        refresh()
    end }))
    form:setFocus(list)
    ids = nil
    refresh()
end

form.onResize = layout
local timer = os.startTimer(1)
form.onEvent = function(ev, id)
    if ev == "timer" and id == timer then
        refresh()
        timer = os.startTimer(1)
    end
end
layout()
ui.run(form)
