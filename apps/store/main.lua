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
local tab = "browse"             -- browse | installed | updates
local query = ""
local showing                    -- the app whose page is open, or nil
local scroll = 0
local status = ""
local busy = false

local ORANGE, DARK = colors.orange, colors.gray

------------------------------------------------------------------ data
local function refreshInstalled()
    installed = installer.installedFromStore()
end

local function load()
    status = "Loading the store..."
    form:draw()
    apps, loadErr = installer.catalogue()
    refreshInstalled()
    latest = {}
    if apps then
        for _, app in ipairs(apps) do latest[app.id] = installer.latest(app) end
        status = ""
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
        local want = tab == "browse" or (tab == "installed" and installed[app.id]) or (tab == "updates" and hasUpdate(app))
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
    if e == "phoenix" then return (phoenix.eula()) end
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
    busy = true
    local updating = installed[app.id] ~= nil
    local id, err = installer.installApp(app, function(done, total, file)
        status = (updating and "Updating" or "Installing") .. " " .. app.name .. "... " .. done .. " of " .. total
        form:draw()
    end)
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
    if have then phoenix.launch(have.id) end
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

local PLAIN_ICON = { { "\131\131\131\131", "bbbb", "0000" }, { "\143\143\143\143", "0000", "____" } }

-- A button drawn by hand; returns its x range so clicks can find it.
local function button(x, y, text, primary)
    local label = " " .. text .. " "
    write(x, y, label, primary and colors.white or colors.black, primary and ORANGE or colors.lightGray)
    return { x1 = x, x2 = x + #label - 1, y = y }
end

local function inside(b, x, y) return b and y == b.y and x >= b.x1 and x <= b.x2 end

------------------------------------------------------------------ the list
local list = { x = 1, y = 3, rows = {} }
function list:hit(x, y) return not showing and y >= self.y and y < self.y + self.h end
function list:draw()
    if showing then return end
    local w = t.getSize()
    self.rows = {}
    t.setBackgroundColour(colors.white)
    if not apps then
        write(3, self.y + 1, loadErr and ("Couldn't load the store: " .. loadErr) or "Loading...", colors.gray, colors.white)
        if loadErr then self.retry = button(3, self.y + 3, "Try again", true) end
        return
    end
    local items = visible()
    if #items == 0 then
        local msg = (tab == "updates" and "Everything is up to date.") or (tab == "installed" and "Nothing installed from the store yet.")
            or (query ~= "" and ("Nothing matches \"" .. query .. "\".")) or "The store is empty."
        write(3, self.y + 1, msg, colors.gray, colors.white)
        return
    end
    local per = 3
    local fit = math.max(1, math.floor(self.h / per))
    scroll = math.max(0, math.min(scroll, #items - fit))
    for i = 1, fit do
        local app = items[i + scroll]
        if not app then break end
        local y = self.y + (i - 1) * per
        drawIcon(2, y, app.icon or PLAIN_ICON, colors.white)
        write(7, y, app.name, colors.black, colors.white)
        write(7 + #app.name + 1, y, (app.category or ""), colors.lightGray, colors.white)
        local summary = app.summary or ""
        local room = w - 7 - 12
        if #summary > room then summary = summary:sub(1, room - 2) .. ".." end
        write(7, y + 1, summary, colors.gray, colors.white)
        local b
        if busy then
            b = nil
        elseif hasUpdate(app) then
            b = button(w - 9, y, "Update", true)
        elseif installed[app.id] then
            b = button(w - 9, y, " Open ", false)
        else
            b = button(w - 10, y, "Install", true)
        end
        self.rows[#self.rows + 1] = { y1 = y, y2 = y + per - 1, app = app, button = b }
    end
    if #items > fit then
        write(w, self.y, scroll > 0 and "\30" or " ", colors.gray, colors.white)
        write(w, self.y + self.h - 1, scroll + fit < #items and "\31" or " ", colors.gray, colors.white)
    end
end
function list:click(_, x, y)
    if self.retry and inside(self.retry, x, y) then self.retry = nil load() return end
    for _, r in ipairs(self.rows) do
        if y >= r.y1 and y <= r.y2 then
            if inside(r.button, x, y) then
                if hasUpdate(r.app) or not installed[r.app.id] then install(r.app) else open(r.app) end
            else
                showing = r.app
            end
            return
        end
    end
end
function list:scroll(d) scroll = scroll + d end

------------------------------------------------------------------ an app's page
local page = { x = 1, y = 3 }
function page:hit(x, y) return showing ~= nil and y >= self.y end
function page:draw()
    local app = showing
    if not app then return end
    local w = t.getSize()
    self.buttons = {}
    self.back = button(2, self.y, "\17 Back", false)
    local big = app.iconBig and w >= 60
    local icon = big and app.iconBig or app.icon or PLAIN_ICON
    local ty = self.y + 2
    drawIcon(2, ty, icon, colors.white)
    local tx = 2 + #icon[1][1] + 2
    write(tx, ty, app.name, colors.black, colors.white)
    write(tx, ty + 1, (app.author or "Unknown") .. "  \7  " .. (app.category or "App"), colors.gray, colors.white)
    local have = installed[app.id]
    local ver = "Version " .. tostring(latest[app.id] or app.version or "?")
    if have then ver = ver .. "  (installed: " .. tostring(have.version) .. ")" end
    write(tx, ty + 2, ver, colors.gray, colors.white)
    local by = ty + #icon + 1
    local bx = 2
    local function add(text, primary, fn)
        local b = button(bx, by, text, primary)
        b.fn = fn
        self.buttons[#self.buttons + 1] = b
        bx = b.x2 + 2
    end
    if not busy then
        if not have then
            add("Install", true, function() install(app) end)
        else
            if hasUpdate(app) then add("Update", true, function() install(app) end) end
            add("Open", not hasUpdate(app), function() open(app) end)
            add("Remove", false, function() remove(app) end)
        end
    end
    local y = by + 2
    local _, h = t.getSize()
    -- what it needs always shows; the description gets whatever room is left
    local last = h - 1
    if app.needs then
        local needs = ui.wrap("Needs: " .. app.needs, w - 4)
        last = h - 1 - #needs
        for i, line in ipairs(needs) do write(2, last + i, line, colors.gray, colors.white) end
        last = last - 1
    end
    local lines = ui.wrap(app.description or app.summary or "", w - 4)
    for i, line in ipairs(lines) do
        if y > last then break end
        if y == last and i < #lines then line = line:sub(1, w - 7) .. "..." end
        write(2, y, line, colors.black, colors.white)
        y = y + 1
    end
end
function page:click(_, x, y)
    if inside(self.back, x, y) then showing = nil return end
    for _, b in ipairs(self.buttons or {}) do
        if inside(b, x, y) then b.fn() return end
    end
end

------------------------------------------------------------------ tabs and search
local bar = { x = 1, y = 1 }
function bar:hit(x, y) return y == 1 and (not self.searchX or x < self.searchX) end
function bar:draw()
    local w = t.getSize()
    write(1, 1, (" "):rep(w), colors.white, ORANGE)
    write(2, 1, "\4", colors.yellow, ORANGE)
    self.tabs = {}
    local x = 4
    local n = updateCount()
    for _, tb in ipairs({ { "browse", "Browse" }, { "installed", "Installed" }, { "updates", n > 0 and ("Updates " .. n) or "Updates" } }) do
        local on = tab == tb[1] and not showing
        local label = " " .. tb[2] .. " "
        write(x, 1, label, on and ORANGE or colors.white, on and colors.white or ORANGE)
        self.tabs[#self.tabs + 1] = { x1 = x, x2 = x + #label - 1, y = 1, id = tb[1] }
        x = x + #label
    end
    self.searchX = x + 2
    -- second row: what's showing
    local info
    if showing then info = " " .. showing.name
    elseif not apps then info = " Ember Store"
    else
        local n2 = #visible()
        info = " " .. n2 .. (n2 == 1 and " app" or " apps") .. (query ~= "" and ("  \26 \"" .. query .. "\"") or "")
    end
    write(1, 2, ui.fit(info, w), colors.lightGray, DARK)
end
function bar:click(_, x, y)
    for _, tb in ipairs(self.tabs or {}) do
        if x >= tb.x1 and x <= tb.x2 then
            tab, showing, scroll = tb.id, nil, 0
            return
        end
    end
end

------------------------------------------------------------------ layout
local search
local statusLine = { x = 1 }
function statusLine:hit() return false end
function statusLine:draw()
    local w, h = t.getSize()
    if status ~= "" then write(1, h, ui.fit(" " .. status, w), colors.white, DARK) end
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    form:add(bar)
    bar:draw() -- works out where the search box goes
    local sw = math.max(6, w - bar.searchX)
    search = form:add(ui.input({
        x = bar.searchX, y = 1, w = sw, placeholder = "Search",
        onChange = function(self) query = self.value; scroll = 0; showing = nil end,
    }))
    list.h = h - 3
    form:add(list)
    form:add(page)
    form:add(statusLine)
    form:setFocus(list)
end

form.onResize = layout
form.onKey = function(k)
    if k == keys.backspace and showing then showing = nil return true end
    if k == keys.down then scroll = scroll + 1 return true end
    if k == keys.up then scroll = scroll - 1 return true end
end
layout()
load()
-- Started with an app's id (e.g. from a link): open its page
local want = ...
if type(want) == "string" and apps then
    for _, app in ipairs(apps) do if app.id == want then showing = app end end
end
ui.run(form)
