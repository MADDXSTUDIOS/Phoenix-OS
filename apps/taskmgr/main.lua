-- Task Manager: what's running, grouped into programs (by app, each opening up to
-- show its windows) and background processes, with how much of the computer's time
-- each one is using. Usage is averaged over the last few seconds, so a quick burst
-- doesn't make the numbers jump about.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local list, busyLabel
local open = {} -- app groups opened up to show their windows
local rows = {} -- what each list row is: { kind = "head" | "app" | "proc" | "system", ... }

-- Samples of the running totals, to work out usage over the last few seconds.
local WINDOW = 3000
local samples = {}
local function sample()
    local now = phoenix.proc.stats()
    local per = {}
    for _, p in ipairs(phoenix.proc.list()) do per[p.pid] = p.cpu end
    samples[#samples + 1] = { stats = now, per = per }
    while #samples > 2 and now.now - samples[1].stats.now > WINDOW do table.remove(samples, 1) end
end

-- Share of the time (0..100) since the oldest sample.
local function usage()
    local first, last = samples[1], samples[#samples]
    local span = last.stats.now - first.stats.now
    local out = { procs = {} }
    if span <= 0 then
        out.busy, out.system = 0, 0
        return out
    end
    local function pct(ms) return math.max(0, math.min(100, ms / span * 100)) end
    for pid, cpu in pairs(last.per) do out.procs[pid] = pct(cpu - (first.per[pid] or 0)) end
    out.busy = pct(last.stats.busy - first.stats.busy)
    out.system = pct((last.stats.busy - first.stats.busy) - (last.stats.programs - first.stats.programs))
    return out
end

local function pctText(v)
    if v < 0.1 then return "0%" end
    return ("%.1f%%"):format(v)
end

local function refresh()
    sample()
    local use = usage()
    local w = list.w - 1
    local keep = rows[list.sel]
    local items = {}
    rows = {}
    local function add(row, text, value, fg)
        local v = value and pctText(value) or ""
        local room = w - #v - 1
        if #text > room then text = text:sub(1, room - 1) .. "\187" end
        items[#items + 1] = { text = text .. (" "):rep(w - #text - #v) .. v, fg = fg }
        rows[#rows + 1] = row
    end

    -- programs: anything with a window, grouped by app
    local groups, order, background = {}, {}, {}
    for _, p in ipairs(phoenix.proc.list()) do
        if p.window and not p.system then
            local key = p.app or ("pid" .. p.pid)
            local g = groups[key]
            if not g then
                g = { key = key, name = p.appName or p.name or p.window, procs = {}, use = 0 }
                groups[key] = g
                order[#order + 1] = g
            end
            g.procs[#g.procs + 1] = p
            g.use = g.use + (use.procs[p.pid] or 0)
        else
            background[#background + 1] = p
        end
    end
    table.sort(order, function(a, b) return a.name:lower() < b.name:lower() end)

    add({ kind = "head" }, "Programs (" .. #order .. ")", nil, colors.blue)
    for _, g in ipairs(order) do
        local many = #g.procs > 1
        local arrow = many and (open[g.key] and "\31 " or "\16 ") or "  "
        add({ kind = "app", group = g }, arrow .. g.name .. (many and (" (" .. #g.procs .. ")") or ""), g.use)
        if many and open[g.key] then
            for _, p in ipairs(g.procs) do
                add({ kind = "proc", pid = p.pid }, "    " .. (p.window or p.name), use.procs[p.pid] or 0, colors.gray)
            end
        end
    end
    add({ kind = "head" }, "Background processes (" .. (#background + 1) .. ")", nil, colors.blue)
    add({ kind = "system" }, "  Phoenix OS (system)", use.system)
    for _, p in ipairs(background) do
        add({ kind = "proc", pid = p.pid }, "  " .. (p.name or "process"), use.procs[p.pid] or 0)
    end

    list:setItems(items, true)
    -- keep the same thing picked as the list changes under it
    list.sel = 0
    if keep then
        for i, r in ipairs(rows) do
            if r.kind == keep.kind and ((r.pid and r.pid == keep.pid) or (r.group and keep.group and r.group.key == keep.group.key)) then
                list.sel = i
            end
        end
    end
    busyLabel.text = "Busy " .. pctText(use.busy)
end

local function endSelected()
    local r = rows[list.sel]
    if not r then return end
    local pids = {}
    if r.kind == "app" then
        for _, p in ipairs(r.group.procs) do pids[#pids + 1] = p.pid end
    elseif r.kind == "proc" then
        pids[1] = r.pid
    else
        return
    end
    for _, pid in ipairs(pids) do
        local ok, err = phoenix.proc.kill(pid)
        if not ok then ui.message(t, "Task Manager", err) break end
    end
    refresh()
end

local function toggle(i)
    local r = rows[i]
    if r and r.kind == "app" and #r.group.procs > 1 then
        open[r.group.key] = not open[r.group.key]
        refresh()
    end
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    form:add(ui.label({ x = 1, y = 1, w = w, text = " Name" .. (" "):rep(w - 12) .. "Usage ", fg = colors.white, bg = colors.gray }))
    list = form:add(ui.list({ x = 1, y = 2, w = w, h = h - 3,
        onOpen = function(_, i) toggle(i) end }))
    -- a click on the arrow opens or closes the group
    local click = list.click
    list.click = function(self, button, x, y)
        local i = self.top + (y - self.y)
        click(self, button, x, y)
        if button == 1 and x <= self.x + 2 then toggle(i) end
    end
    busyLabel = form:add(ui.label({ x = 2, y = h, w = w - 14, text = "", fg = colors.gray }))
    form:add(ui.button({ x = w - 11, y = h, w = 11, text = "End task", bg = colors.red, fg = colors.white, onClick = endSelected }))
    form:setFocus(list)
    refresh()
end

form.onResize = layout
local timer = os.startTimer(1)
form.onEvent = function(ev, id)
    if ev == "timer" and id == timer then
        refresh()
        timer = os.startTimer(1)
    elseif ev == "key" and (id == keys.right or id == keys.left) then
        local r = rows[list.sel]
        if r and r.kind == "app" and (open[r.group.key] or false) ~= (id == keys.right) then toggle(list.sel) end
    end
end
layout()
ui.run(form)
