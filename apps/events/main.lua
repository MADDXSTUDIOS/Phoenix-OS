-- Event Viewer: Phoenix's event log (/etc/events.log). Sign-ins and failed ones,
-- Allow / Block answers, administrator sign-offs, updates, errors. Save keeps a copy as
-- a text file. Administrators only: standard users get the administrator box first.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)

local onlyWarnings = false
local entries, list, detail, status = {}, nil, nil, nil
local COLOUR = { WARN = colors.orange, ERROR = colors.red, INFO = colors.black }

local function load()
    local text, err = phoenix.events()
    entries = {}
    local items = {}
    if not text then
        status.text = err
        list:setItems({})
        return
    end
    for line in text:gmatch("[^\n]+") do
        local date, time, level, msg = line:match("^(%S+) (%S+) %[(%u+)%] (.*)$")
        if date and (not onlyWarnings or level ~= "INFO") then
            table.insert(entries, 1, { date = date, time = time, level = level, msg = msg })
        end
    end
    for _, e in ipairs(entries) do
        local mark = e.level == "INFO" and " " or "!"
        items[#items + 1] = { text = mark .. e.date:sub(6) .. " " .. e.time:sub(1, 5) .. "  " .. e.msg, fg = COLOUR[e.level] or colors.black }
    end
    if #items == 0 then items[1] = { text = " Nothing logged" .. (onlyWarnings and " needing attention." or "."), fg = colors.gray } end
    list:setItems(items)
    local warns = 0
    for _, e in ipairs(entries) do if e.level ~= "INFO" then warns = warns + 1 end end
    status.text = #entries .. " events" .. (onlyWarnings and "" or (", " .. warns .. " warnings")) .. ", newest first"
    detail.text = ""
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    if not phoenix.isAdmin() then
        list = nil -- (nothing to fill in until someone unlocks it)
        form:add(ui.label({ x = 2, y = 2, w = w - 2, text = "The event log is for administrators.", fg = colors.gray }))
        form:add(ui.button({ x = 2, y = 4, text = "Unlock", onClick = function()
            if phoenix.elevate("look at the event log") then layout() load() end
        end }))
        return
    end
    local x = 1
    local function button(text, fn, on)
        local b = form:add(ui.button({ x = x, y = 1, text = text, focusable = false, onClick = fn }))
        if on then b.bg, b.fg = colors.blue, colors.white end
        x = x + #text + 3
    end
    button("All", function() onlyWarnings = false layout() load() end, not onlyWarnings)
    button("Warnings", function() onlyWarnings = true layout() load() end, onlyWarnings)
    button("Reload", function() load() end)
    button("Save", function()
        -- the whole log as it stands, as a text file, wherever you pick
        local text = phoenix.events()
        if not text then return end
        local path = ui.fileDialog(t, { mode = "save", title = "Save event log", remember = "events",
            name = "events-" .. os.date("%Y-%m-%d") .. ".txt" })
        if not path then return end
        local f, err = fs.open(path, "w")
        if not f then ui.message(t, "Event Viewer", err or ("Couldn't save " .. path)) return end
        f.write(text)
        f.close()
        status.text = "Saved to " .. path
    end)
    button("Report", function()
        -- a problem report for the selected event: what happened, the events just
        -- before it, and this computer's Phoenix details, ready to send to Phoenix Software
        local i = (list.sel and list.sel > 0) and list.sel or 1 -- nothing picked: the newest
        local e = entries[i]
        if not e then status.text = "Pick an event first" return end
        local info = phoenix.system.info()
        local lines = {
            "Phoenix OS problem report",
            ("Phoenix OS %s %s (build %s)%s"):format(phoenix.edition or "", info.version or phoenix.version or "?",
                tostring(info.build or "?"), phoenix.dev and " dev" or ""),
            ("%s, screen %dx%d, %d KB free"):format(tostring(info.host), info.width or 0, info.height or 0,
                math.floor((info.free or 0) / 1024)),
            "",
            "The event:",
            e.date .. " " .. e.time .. " [" .. e.level .. "] " .. e.msg,
            "",
            "Just before it:",
        }
        for j = math.min(#entries, i + 15), i + 1, -1 do
            local b = entries[j]
            lines[#lines + 1] = b.date .. " " .. b.time .. " [" .. b.level .. "] " .. b.msg
        end
        local path = ui.fileDialog(t, { mode = "save", title = "Save problem report", remember = "events",
            name = "phoenix-report-" .. os.date("%Y-%m-%d") .. ".txt" })
        if not path then return end
        local f, err = fs.open(path, "w")
        if not f then ui.message(t, "Event Viewer", err or ("Couldn't save " .. path)) return end
        f.write(table.concat(lines, "\n") .. "\n")
        f.close()
        status.text = "Report saved to " .. path
    end)
    button("Clear", function()
        if ui.message(t, "Event Viewer", "Delete every event in the log?", { "Clear", "Cancel" }) == 1 then
            phoenix.clearEvents()
            load()
        end
    end)
    list = form:add(ui.list({ x = 1, y = 3, w = w, h = h - 5, items = {} }))
    detail = form:add(ui.label({ x = 2, y = h - 1, w = w - 2, text = "", fg = colors.gray }))
    status = form:add(ui.label({ x = 2, y = h, w = w - 2, text = "", fg = colors.gray }))
    list.onSelect = function(_, i)
        local e = entries[i]
        -- the whole message (the list cuts long ones off), with when and how serious
        if e then detail.text = e.level .. " " .. e.date .. " " .. e.time .. ": " .. e.msg end
    end
    form:setFocus(list)
end

form.onResize = function() layout() if list then load() end end
layout()
if list then load() end
ui.run(form)
