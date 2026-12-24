-- Ember Store: browse, install, update and remove apps for Phoenix OS.
-- The list of apps comes from the EmberStorePhoenixOS repo (apps.cfg); installs go
-- in /opt like anything from Add Program, so they show up under Programs.
local ui = require("ui")
local installer = require("installer")
local t = term.current()
local form = ui.form(t)

local apps, loadErr = nil, nil   -- the store's list
local installed = {}             -- [store id] = { version, name, id }
local latest = {}                -- [store id] = newest version
local section = "explore"        -- explore | installed | updates | a category name
local query = ""
local search -- the search box (made again whenever the window's laid out)
local showing                    -- the app whose page is open, or nil
local scroll = 0
local status = ""
local fellBack = false  -- dev build showing the main list (dev list failed)
local busy = false

local ORANGE, DARK = colors.orange, colors.gray

------------------------------------------------------------------ data
local function refreshInstalled()
    installed = installer.installedFromStore()
end

local function load()
    status = "Loading the store..."
    form:draw()
    local saved
    apps, loadErr, saved, fellBack = installer.catalogue()
    refreshInstalled()
    latest = {}
    if apps then
        for _, app in ipairs(apps) do latest[app.id] = installer.latest(app) end
        status = fellBack and "Dev list failed: showing main Store"
            or saved and "Couldn't load the new list: showing the saved one" or ""
    else
        status = loadErr
    end
end

local function hasUpdate(app)
    local have = installed[app.id]
    return have and latest[app.id] and installer.newer(latest[app.id], have.version)
end

local function visible()
    local out = {}
    for _, app in ipairs(apps or {}) do
        local q = query:lower()
        local match = q == "" or app.name:lower():find(q, 1, true) or (app.summary or ""):lower():find(q, 1, true)
            or (app.category or ""):lower():find(q, 1, true)
        local want = section == "explore" or (section == "installed" and installed[app.id])
            or (section == "updates" and hasUpdate(app)) or (section == "tools" and app.kind == "tool")
            or (section == "official" and app.badge == "official") or (section == "verified" and app.badge == "verified")
            or (app.category or "Other") == section
        if match and want then out[#out + 1] = app end
    end
    return out
end

local function updateCount()
    local n = 0
    for _, app in ipairs(apps or {}) do if hasUpdate(app) then n = n + 1 end end
    return n
end

------------------------------------------------------------------ actions
-- An app's licence, if its listing has one: eula = "phoenix" (the Phoenix Software
-- licence), a link to a text file, or the text itself.
local function licence(app)
    local e = app.eula
    if type(e) ~= "string" or e == "" then return nil end
    if e == "phoenix" then return (phoenix.eula("app", app.name)) end
    if e:match("^https?://") then
        local res = http.get(e)
        if not res then return false end
        local text = res.readAll()
        res.close()
        return text
    end
    return e
end

local function install(app)
    if busy then return end
    -- Standard users: an administrator signs off first, before any licence.
    if not phoenix.isAdmin() and not phoenix.elevate("install " .. app.name) then
        status = "Only administrators can install apps."
        return
    end
    -- New installs show the app's licence first, if it has one.
    if not installed[app.id] then
        local text = licence(app)
        if text == false then status = "Couldn't load the licence for " .. app.name .. "." return end
        if text and ui.document(t, app.name .. " licence", text, { "I agree", "Decline" }) ~= 1 then
            status = app.name .. " wasn't installed: the licence wasn't agreed to."
            return
        end
        form:draw()
    end
    local updating = installed[app.id] ~= nil
    -- where it goes: this computer or a floppy disk, and the desktop or not.
    -- An update goes wherever it already is.
    local opts = {}
    if updating then
        local onDisk, why = installer.floppyOf(app.id)
        if onDisk == nil then status = why .. " to update " .. app.name .. "." return end
        opts.floppy = onDisk or nil
    elseif app.kind ~= "tool" then
        local choice = installer.ask(t, app.name, { desktop = true })
        form:draw()
        if not choice then status = app.name .. " wasn't installed." return end
        opts = choice
    end
    busy = true
    local id, err = installer.installApp(app, function(done, total, file)
        status = (updating and "Updating" or "Installing") .. " " .. app.name .. "... " .. done .. " of " .. total
        form:draw()
    end, opts)
    busy = false
    if id then
        status = app.name .. (updating and " updated to " or " installed, version ") .. tostring(err)
    else
        status = err
    end
    refreshInstalled()
end

local function remove(app)
    local have = installed[app.id]
    if not have then return end
    if ui.message(t, "Remove " .. app.name, "Remove " .. app.name .. " from this computer?", { "Remove", "Cancel" }) == 1 then
        local ok, err = installer.uninstall(have.id)
        status = ok and (app.name .. " removed.") or err
        refreshInstalled()
    end
end

local function open(app)
    local have = installed[app.id]
    if not have then return end
    -- a Shell tool is used from Shell
    if app.kind == "tool" then phoenix.launch("shell") else phoenix.launch(have.id) end
end

------------------------------------------------------------------ drawing helpers
local function write(x, y, text, fg, bg)
    t.setCursorPos(x, y)
    if fg then t.setTextColour(fg) end
    if bg then t.setBackgroundColour(bg) end
    t.write(text)
end

local function drawIcon(x, y, icon, bg)
    local hex = ("%x"):format(math.floor(math.log(bg) / math.log(2) + 0.5))
    for i, part in ipairs(icon) do
        t.setCursorPos(x, y + i - 1)
        t.blit(part[1], part[2]:gsub("_", hex), part[3]:gsub("_", hex))
    end
end

-- Badges, from the store list: "official" (made by Phoenix Software) or "verified"
-- (someone else's app, checked by Phoenix Software). Only Phoenix Software can edit
-- the store list, so a badge can't be faked.
-- Everything else: other people's apps, not checked by us.
local UNVERIFIED = "\7 Unverified"
local BADGES = {
    official = { text = "\7 Official", fg = colors.orange, explain = "Made by Phoenix Software" },
    verified = { text = "\7 Verified", fg = colors.blue, explain = "Checked by Phoenix Software" },
}

-- Shell tools without their own icon: a little terminal
local TOOL_ICON = { { "\136\144\128\128", "00ff", "ffff" }, { "\130\128\131\128", "0f0f", "ffff" } }
local PLAIN_ICON = { { "\131\131\131\131", "bbbb", "0000" }, { "\143\143\143\143", "0000", "____" } }
local function iconOf(app) return app.icon or (app.kind == "tool" and TOOL_ICON) or PLAIN_ICON end

-- A button drawn by hand; returns its x range so clicks can find it.
local function button(x, y, text, primary)
    local label = " " .. text .. " "
    write(x, y, label, primary and colors.white or colors.black, primary and ORANGE or colors.lightGray)
    return { x1 = x, x2 = x + #label - 1, y = y }
end

-- Everything below draws in the Ubuntu App Center style: a header with search, a
-- sidebar of sections (folded away on narrow windows), and the main area with a
-- featured banner and cards, or an app's page.

local SIDE = 13          -- sidebar width (with its gap)
local sideOpen = false   -- on narrow windows: the sidebar is showing over the content
local featured = 1       -- which featured app the banner shows
local hits = {}          -- clickable things drawn this time: { x1, x2, y1, y2, fn }

local function hasSidebar(w) return w >= 44 end

local function hit(x1, y1, x2, y2, fn) hits[#hits + 1] = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, fn = fn } end

local function categories()
    local seen, out = {}, {}
    for _, app in ipairs(apps or {}) do
        local c = app.category or "Other"
        if not seen[c] then seen[c] = true out[#out + 1] = c end
    end
    table.sort(out)
    return out
end

local function featuredApps()
    local out = {}
    for _, app in ipairs(apps or {}) do if app.featured then out[#out + 1] = app end end
    if #out == 0 then for _, app in ipairs(apps or {}) do out[#out + 1] = app end end
    return out
end

local SECTION_ICON = { explore = "\4", installed = "\25", updates = "\24", tools = ">", official = "\7", verified = "\7" }
local SECTION_FG = { official = colors.orange, verified = colors.blue }
local CAT_ICON = { Music = "\14", Games = "\6", Internet = "\7", Tools = "\15", Network = "\29" }
local function sectionName(s)
    return s == "explore" and "Explore" or s == "installed" and "Installed" or s == "updates" and "Updates"
        or s == "tools" and "Shell tools" or s == "official" and "Official" or s == "verified" and "Verified" or s
end

------------------------------------------------------------------ the main area
-- Drawn with a scroll offset; anything outside [top, bottom] isn't drawn.
local main = { x = 1, y = 2 }
local top, bottom, contentH = 2, 2, 0

local function mwrite(x, y, text, fg, bg)
    if y >= top and y <= bottom then write(x, y, text, fg, bg) end
end
local function mfill(x, y, w, h, bg)
    for r = y, y + h - 1 do mwrite(x, r, (" "):rep(w), bg, bg) end
end
local function micon(x, y, icon, bg)
    for i, part in ipairs(icon) do
        if y + i - 1 >= top and y + i - 1 <= bottom then drawIcon(x, y + i - 1, { part }, bg) end
    end
end
local function mbutton(x, y, text, primary, fn)
    local label = " " .. text .. " "
    mwrite(x, y, label, primary and colors.white or colors.black, primary and ORANGE or colors.lightGray)
    if y >= top and y <= bottom then hit(x, y, x + #label - 1, y, fn) end
    return x + #label
end

-- one app as a card: icon, name, one line about it, badge (or what's going on with it)
local function card(x, y, cw, app)
    mfill(x, y, cw, 3, colors.lightGray)
    local icon = iconOf(app)
    micon(x + 1, y, icon, colors.lightGray)
    -- a column of space between the icon and the words, and one at the right edge
    local tx = x + #icon[1][1] + 2
    local room = cw - (tx - x) - 1
    mwrite(tx, y, ui.fit(app.name, room), colors.black, colors.lightGray)
    mwrite(tx, y + 1, ui.fit(app.summary or "", room), colors.gray, colors.lightGray)
    local b = BADGES[app.badge or ""]
    if hasUpdate(app) then mwrite(tx, y + 2, ui.fit("\24 Update", room), ORANGE, colors.lightGray)
    elseif installed[app.id] then mwrite(tx, y + 2, ui.fit("Installed", room), colors.gray, colors.lightGray)
    elseif b then mwrite(tx, y + 2, ui.fit(b.text, room), b.fg, colors.lightGray)
    else mwrite(tx, y + 2, ui.fit(UNVERIFIED, room), colors.gray, colors.lightGray) end
    if y + 2 >= top and y <= bottom then hit(x, math.max(y, top), x + cw - 1, math.min(y + 2, bottom), function() showing = app scroll = 0 end) end
end

local function grid(x, y, w, list)
    local cols = math.max(1, math.floor((w + 1) / 20))
    local cw = math.floor((w - (cols - 1)) / cols)
    for i, app in ipairs(list) do
        local cx = x + ((i - 1) % cols) * (cw + 1)
        local cy = y + math.floor((i - 1) / cols) * 4
        card(cx, cy, cw, app)
    end
    return y + math.ceil(#list / cols) * 4
end

local function drawHome(x, y, w)
    if fellBack then
        mfill(x, y, w, 2, ORANGE)
        mwrite(x + 1, y, ui.fit("\19 Dev catalogue didn't load", w - 2), colors.white, ORANGE)
        mwrite(x + 1, y + 1, ui.fit("Showing the main Store instead.", w - 2), colors.white, ORANGE)
        y = y + 3
    end
    local feats = featuredApps()
    if query == "" and section == "explore" and #feats > 0 then
        featured = ((featured - 1) % #feats) + 1
        local app = feats[featured]
        mfill(x, y, w, 5, DARK)
        mwrite(x + 1, y, "FEATURED", ORANGE, DARK)
        local icon = app.iconBig or iconOf(app)
        micon(x + 1, y + 1, icon, DARK)
        local tx = x + 2 + #icon[1][1]
        mwrite(tx, y + 1, ui.fit(app.name, w - (tx - x) - 1), colors.white, DARK)
        mwrite(tx, y + 2, ui.fit(app.summary or "", w - (tx - x) - 1), colors.lightGray, DARK)
        if not busy then
            if not installed[app.id] then mbutton(tx, y + 3, "Install", true, function() install(app) end)
            else mbutton(tx, y + 3, "Open", true, function() open(app) end) end
        end
        if y + 1 >= top then hit(x, y, x + w - 1, y + 2, function() showing = app scroll = 0 end) end
        if #feats > 1 then
            local dots = ""
            for i = 1, #feats do dots = dots .. (i == featured and "\7" or "\186") .. (i < #feats and " " or "") end
            mwrite(x + w - #dots - 1, y + 4, dots, ORANGE, DARK)
            if y + 4 >= top and y + 4 <= bottom then
                hit(x + w - #dots - 1, y + 4, x + w - 2, y + 4, function() featured = featured + 1 end)
            end
        end
        y = y + 6
    end
    local items = visible()
    local title = query ~= "" and ("Results for \"" .. query .. "\"")
        or section == "explore" and "All apps" or sectionName(section)
    mwrite(x, y, ui.fit(title, w), colors.black, colors.white)
    if query == "" and BADGES[section] then
        y = y + 1
        mwrite(x, y, ui.fit(BADGES[section].explain, w), BADGES[section].fg, colors.white)
    end
    if section == "updates" and #items > 0 and not busy then
        mbutton(x + w - 12, y, "Update all", true, function()
            for _, app in ipairs(visible()) do install(app) end
        end)
    end
    y = y + 1
    if #items == 0 then
        local msg = loadErr and ("Couldn't load the store: " .. tostring(loadErr))
            or (query ~= "" and "Nothing matches that.")
            or (section == "updates" and "Everything is up to date.")
            or (section == "installed" and "Nothing from the store is installed yet.")
            or (section == "verified" and "No verified apps yet. Apps by other people get verified once they've been tested and work properly with Phoenix OS.")
            or "The store is empty."
        for i, line in ipairs(ui.wrap(msg, w)) do mwrite(x, y + i, line, colors.gray, colors.white) end
        if loadErr then mbutton(x, y + 3, "Try again", true, load) end
        return y + 4
    end
    return grid(x, y, w, items)
end

local function drawPage(x, y, w)
    local app = showing
    mbutton(x, y, "\17 " .. sectionName(section), false, function() showing = nil scroll = 0 end)
    y = y + 2
    local icon = (app.iconBig and w >= 30) and app.iconBig or iconOf(app)
    micon(x, y, icon, colors.white)
    local tx = x + #icon[1][1] + 2
    local room = w - (tx - x)
    mwrite(tx, y, ui.fit(app.name, room), colors.black, colors.white)
    local by = app.author or "Unknown"
    local b = BADGES[app.badge or ""]
    mwrite(tx, y + 1, ui.fit(by, room), colors.gray, colors.white)
    if b and #by + 1 + #b.text <= room then mwrite(tx + #by + 1, y + 1, b.text, b.fg, colors.white)
    elseif not b and #by + 1 + #UNVERIFIED <= room then mwrite(tx + #by + 1, y + 1, UNVERIFIED, colors.gray, colors.white) end
    local have = installed[app.id]
    local bx = tx
    if not busy then
        if not have then
            bx = mbutton(bx, y + 2, "Install", true, function() install(app) end) + 1
        else
            if hasUpdate(app) then bx = mbutton(bx, y + 2, "Update", true, function() install(app) end) + 1 end
            bx = mbutton(bx, y + 2, app.kind == "tool" and "Open Shell" or "Open", not hasUpdate(app), function() open(app) end) + 1
            bx = mbutton(bx, y + 2, "Remove", false, function() remove(app) end) + 1
        end
    end
    y = y + math.max(#icon, 3) + 1
    if app.kind == "tool" and type(app.command) == "string" then
        -- how to use it: the command, and examples
        mwrite(x, y, ui.fit("Shell tool: open Shell and type", w), colors.black, colors.white)
        y = y + 1
        local lines = type(app.usage) == "table" and app.usage or { app.command }
        for _, u in ipairs(lines) do
            mwrite(x, y, ui.fit(" " .. tostring(u), w), colors.white, colors.black)
            y = y + 1
        end
        y = y + 1
    end
    if not b then
        -- other people's apps: not checked by us, so say so
        for _, line in ipairs(ui.wrap("\19 Not checked by Phoenix Software. It may not work properly in Phoenix OS.", w)) do
            mwrite(x, y, line, ORANGE, colors.white)
            y = y + 1
        end
    end
    mwrite(x, y, ("\140"):rep(w), colors.lightGray, colors.white)
    y = y + 1
    for _, line in ipairs(ui.wrap(app.description or app.summary or "", w)) do
        mwrite(x, y, line, colors.black, colors.white)
        y = y + 1
    end
    y = y + 1
    local info = {
        { "Version", tostring(latest[app.id] or app.version or "?") },
    }
    if have then info[#info + 1] = { "Installed", tostring(have.version) } end
    info[#info + 1] = { "Category", app.category or "Other" }
    local function kb(n) return n >= 1024 and (math.ceil(n / 1024) .. " KB") or (n .. " bytes") end
    if type(app.installed) == "number" and app.badge == "official" then
        -- Phoenix Software's apps are packed when they're installed: what matters is the space they take
        info[#info + 1] = { "Size", kb(app.installed) .. " installed" .. (type(app.size) == "number" and (" (" .. kb(app.size) .. " download)") or "") }
    elseif type(app.size) == "number" then
        info[#info + 1] = { "Size", kb(app.size) }
    end
    if b then info[#info + 1] = { "Publisher", b.explain } end
    if app.needs then info[#info + 1] = { "Needs:", app.needs } end
    for _, kv in ipairs(info) do
        mwrite(x, y, kv[1], colors.gray, colors.white)
        local lines = ui.wrap(kv[2], math.max(8, w - 11))
        for i, line in ipairs(lines) do mwrite(x + 11, y + i - 1, line, colors.black, colors.white) end
        y = y + #lines
    end
    return y
end

function main:hit(x, y) return y >= 2 end
function main:draw()
    local w, h = t.getSize()
    hits = {}
    local side = hasSidebar(w)
    local x0 = side and SIDE + 1 or 2
    local mw = w - x0 - (side and 0 or 1)
    top, bottom = 2, h - (status ~= "" and 1 or 0)
    t.setBackgroundColour(colors.white)
    for r = top, bottom do write(side and SIDE or 1, r, (" "):rep(w - (side and SIDE or 1) + 1), nil, colors.white) end
    -- draw once to measure, then for real with the scroll offset clamped
    local function render(off)
        local y0 = top + 1 - off
        if showing then return drawPage(x0 + 1, y0, mw - 2) - y0 end
        return drawHome(x0, y0 - 1, mw) - (y0 - 1)
    end
    local saveTop, saveBottom = top, bottom
    top, bottom = -1, -2 -- measuring: draw nothing
    contentH = render(0)
    hits = {}
    top, bottom = saveTop, saveBottom
    local view = bottom - top + 1
    scroll = math.max(0, math.min(scroll, contentH - view + 1))
    render(scroll)
    if contentH > view then
        mwrite(w, top, scroll > 0 and "\30" or " ", colors.gray, colors.white)
        mwrite(w, bottom, scroll + view <= contentH and "\31" or " ", colors.gray, colors.white)
    end
    -- the sidebar (or, on narrow windows, over the top when opened)
    if side or sideOpen then
        local sw = SIDE - 1
        for r = 2, h - (status ~= "" and 1 or 0) do write(1, r, (" "):rep(sw), nil, colors.black) end
        local items = { "explore", "official", "verified", false }
        for _, c in ipairs(categories()) do items[#items + 1] = c end
        for _, app in ipairs(apps or {}) do
            if app.kind == "tool" then items[#items + 1] = "tools" break end
        end
        items[#items + 1] = false
        items[#items + 1] = "installed"
        items[#items + 1] = "updates"
        local y = 3
        for _, it in ipairs(items) do
            if y > h - 1 then break end
            if it then
                local on = it == section and not showing
                local bg = on and DARK or colors.black
                write(1, y, (" "):rep(sw), nil, bg)
                if on then write(1, y, "\149", ORANGE, bg) end
                -- (Shell tools is "Commands" here: the sidebar is narrow)
                local label = (SECTION_ICON[it] or CAT_ICON[it] or "\7") .. " " .. (it == "tools" and "Commands" or sectionName(it))
                local n = it == "updates" and updateCount() or 0
                local room = sw - 1 - (n > 0 and #tostring(n) + 1 or 0)
                write(2, y, ui.fit(label, room), on and colors.white or colors.lightGray, bg)
                if SECTION_FG[it] then write(2, y, SECTION_ICON[it], SECTION_FG[it], bg) end
                if n > 0 then write(2 + #ui.fit(label, room), y, " " .. n, ORANGE, bg) end
                local id = it
                hit(1, y, sw, y, function()
                    section, showing, scroll, sideOpen = id, nil, 0, false
                    query = "" if search then search:set("") end
                end)
            end
            y = y + 1
        end
    end
end
function main:click(_, x, y)
    for i = #hits, 1, -1 do
        local b = hits[i]
        if x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2 then b.fn() return end
    end
    if sideOpen then sideOpen = false end
end
function main:scroll(d) scroll = scroll + d * 2 end

------------------------------------------------------------------ header
local header = { x = 1, y = 1 }
function header:hit(x, y) return y == 1 and x < (self.searchX or 0) end
function header:draw()
    local w = t.getSize()
    write(1, 1, (" "):rep(w), colors.white, DARK)
    if hasSidebar(w) then
        write(2, 1, "\4 Ember Store", ORANGE, DARK)
    else
        write(1, 1, " = ", colors.white, DARK)
        write(5, 1, "\4 Store", ORANGE, DARK)
    end
end
function header:click(_, x)
    local w = t.getSize()
    if not hasSidebar(w) and x <= 3 then sideOpen = not sideOpen return end
    section, showing, scroll, query = "explore", nil, 0, ""
    if search then search:set("") end
end

local statusLine = { x = 1 }
function statusLine:hit() return false end
function statusLine:draw()
    local w, h = t.getSize()
    if status ~= "" then write(1, h, ui.fit(" " .. status, w), colors.white, DARK) end
end

local function layout()
    local w = t.getSize()
    form:clear()
    form:add(header)
    local sw = math.min(20, math.max(10, w - 18))
    header.searchX = w - sw
    search = form:add(ui.input({
        x = w - sw, y = 1, w = sw, placeholder = "\26 Search apps", bg = colors.lightGray,
        onChange = function(self) query = self.value; scroll = 0; showing = nil end,
    }))
    -- a resize keeps what was being searched for
    if query ~= "" then search.value = query end
    form:add(main)
    form:add(statusLine)
    form:setFocus(main)
end

-- the banner moves on to the next featured app every few seconds
local turn = os.startTimer(6)
form.onEvent = function(ev, id)
    if ev == "timer" and id == turn then
        if not showing and scroll == 0 then featured = featured + 1 end
        turn = os.startTimer(6)
    end
end
form.onResize = layout
form.onKey = function(k)
    if k == keys.backspace and showing then showing = nil scroll = 0 return true end
    if k == keys.down then scroll = scroll + 1 return true end
    if k == keys.up then scroll = scroll - 1 return true end
    if k == keys.pageDown then scroll = scroll + 8 return true end
    if k == keys.pageUp then scroll = scroll - 8 return true end
end
layout()
load()
-- Started with an app's id (e.g. from a link): open its page
local want = ...
if want == "updates" or want == "update-all" then
    section = "updates"
    if want == "update-all" and apps then
        -- from the "App updates available" notification: install them all straight away
        form:draw()
        for _, app in ipairs(visible()) do install(app) form:draw() end
    end
elseif type(want) == "string" and apps then
    for _, app in ipairs(apps) do if app.id == want then showing = app end end
end
ui.run(form)
