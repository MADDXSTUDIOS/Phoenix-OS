-- Settings: About (version and system information), how the desktop looks, user
-- accounts, updates.
local ui = require("ui")
local t = term.current()
local user, admin = phoenix.user()
local form = ui.form(t)
local pages = { "Personalise", "Users", "Updates", "Display" }
-- CraftOS-PC (the PC and phone app) can add pretend peripherals, so there's a Devices page there
pages[#pages + 1] = "Devices" -- what's attached; dev builds in CraftOS-PC can add pretend ones too
pages[#pages + 1] = "Storage" -- what's using the disk
pages[#pages + 1] = "Sharing" -- sending files between computers
if admin then pages[#pages + 1] = "Security" end -- admins only
pages[#pages + 1] = "About" -- always last
local function pageOf(name)
    for i, n in ipairs(pages) do if n == name then return i end end
    return 1
end
local page = 1
local startWith = ... -- "update": opened from the update notification; "about": the About page
if startWith == "update" then page = pageOf("Updates") end
-- any page by name, e.g. "settings users" in the Shell
if type(startWith) == "string" then
    for i, n in ipairs(pages) do if n:lower() == startWith:lower() then page = i end end
end
local NAV = 13
local rebuild
local pageFocus -- a page that wants the keyboard (Display's monitor list, once one's picked)

local function human(n)
    if type(n) ~= "number" then return "?" end
    if n >= 1048576 then return ("%.1fM"):format(n / 1048576) end
    return ("%dK"):format(n / 1024)
end

local function uptime(s)
    s = math.floor(s)
    if s >= 3600 then return ("%dh %dm"):format(s / 3600, s % 3600 / 60) end
    if s >= 60 then return ("%dm %ds"):format(s / 60, s % 60) end
    return s .. "s"
end

local function heading(x, text)
    form:add(ui.label({ x = x, y = 2, text = text, fg = colors.blue }))
end

local build = {}

-- How much a file or folder takes up (folders: everything in them it's allowed to see).
local function sizeOf(path)
    local ok, total = pcall(function()
        if not fs.exists(path) then return 0 end
        if not fs.isDir(path) then return fs.getSize(path) end
        local n = 0
        for _, name in ipairs(fs.list(path)) do n = n + sizeOf(fs.combine(path, name)) end
        return n
    end)
    return ok and total or 0
end

-- Storage: a bar of used and free space, and what's using it.
build[7] = function(x, w, h)
    heading(x, "Storage")
    local cap = fs.getCapacity and fs.getCapacity("/") or nil
    local free = fs.getFreeSpace("/")
    if cap then
        local used = cap - free
        local barW = w
        local fill = math.floor(used / cap * barW + 0.5)
        local low = free < cap * 0.1
        form:add({ x = x, y = 4, w = barW, h = 1, hit = function() return false end, draw = function(_, tt)
            tt.setCursorPos(x, 4)
            tt.setBackgroundColour(low and colors.red or colors.orange)
            tt.write((" "):rep(fill))
            tt.setBackgroundColour(colors.lightGray)
            tt.write((" "):rep(barW - fill))
        end })
        form:add(ui.label({ x = x, y = 5, w = w, text = human(used) .. " used of " .. human(cap) .. ", " .. human(free) .. " free",
            fg = low and colors.red or colors.gray }))
    else
        form:add(ui.label({ x = x, y = 4, w = w, text = human(free) .. " free" }))
    end
    local function phoenixSize()
        local n = sizeOf("/startup.lua")
        for _, d in ipairs({ "/system", "/lib", "/apps" }) do n = n + sizeOf(d) end
        return n
    end
    local rows = {
        { "Phoenix OS", phoenixSize() },
        { "Apps from the Store", sizeOf("/opt") },
        { "Your files", sizeOf("/usr/" .. user) - sizeOf("/usr/" .. user .. "/.trash") },
        { "Your Recycle Bin", sizeOf("/usr/" .. user .. "/.trash") },
    }
    if admin then
        local others = 0
        if fs.isDir("/usr") then
            for _, name in ipairs(fs.list("/usr")) do
                if name ~= user then others = others + sizeOf("/usr/" .. name) end
            end
        end
        rows[#rows + 1] = { "Other people's files", others }
        rows[#rows + 1] = { "Settings and logs", sizeOf("/etc") }
    end
    for i, r in ipairs(rows) do
        local label, size = r[1], human(r[2])
        form:add(ui.label({ x = x, y = 6 + i, w = w - #size - 1, text = label }))
        form:add(ui.label({ x = x + w - #size, y = 6 + i, w = #size, text = size, fg = colors.gray }))
    end
    local trash = require("trash")
    local n = #trash.list()
    if n > 0 then
        form:add(ui.button({ x = x, y = 8 + #rows, text = "Empty Recycle Bin", onClick = function()
            if ui.message(t, "Empty Recycle Bin", "Delete all " .. n .. " items for good? This can't be undone.", { "Empty", "Cancel" }) == 1 then
                trash.empty()
                phoenix.refreshDesktop()
                rebuild()
            end
        end }))
    end
end

-- Standard users: an administrator signs off with their password (User Account
-- Control), and then this Settings window can change everything.
local function unlockButton(x, y)
    form:add(ui.button({ x = x, y = y, text = "Unlock settings", onClick = function()
        if phoenix.elevate("change settings for this computer") then
            admin = true
            -- the admins-only page appears too (before About, which stays last)
            local has = false
            for _, n in ipairs(pages) do if n == "Security" then has = true end end
            if not has then
                local at = #pages
                table.insert(pages, at, "Security")
                if page >= at then page = page + 1 end -- stay on the page you were on
            end
            rebuild()
        end
    end }))
end

-- The Phoenix Software licence, to read any time.
-- Report a problem: a simple page on the website saying how (Firebird if it's
-- installed; GitHub's own pages are too heavy for it).
local ISSUES = "https://github.com/MADDXSTUDIOS/Phoenix-OS/issues"
local REPORT = "https://phoenixsoftwaremx.github.io/phoenix/help/report.html"
local function reportProblem()
    if phoenix.launch("firebird", REPORT) then return end
    ui.message(t, "Report a problem", "Report problems on GitHub:\n" .. ISSUES ..
        "\n\nGet the Firebird browser from the Ember Store to open it from here.")
end

local function showLicence()
    local text = phoenix.eula()
    ui.document(t, "Licence agreement", text or "The licence file is missing.")
end

-- About: the Phoenix logo and version, this computer's basics, its name, and the licence.
local LOGO = {
    { "\128\128\159\148\128\128", "111011", "110111" },
    { "\128\151\128\128\144\128", "110001", "100011" },
    { "\143\143\143\143\143\143", "110011", "000000" },
}
build[1] = function(x, w)
    local i = phoenix.system.info()
    form:add({
        x = x, y = 2, w = w, h = 3, hit = function() return false end,
        draw = function(_, tt)
            for r, row in ipairs(LOGO) do
                tt.setCursorPos(x, 1 + r)
                tt.blit(row[1], row[2], row[3])
            end
            tt.setBackgroundColour(colors.white)
            tt.setCursorPos(x + 8, 2)
            tt.setTextColour(colors.blue)
            tt.write("Phoenix ")
            tt.setTextColour(colors.orange)
            tt.write("OS")
            tt.setTextColour(colors.black)
            tt.setCursorPos(x + 8, 3)
            tt.write(ui.fit(i.edition .. " " .. i.version, w - 8))
            tt.setTextColour(colors.gray)
            tt.setCursorPos(x + 8, 4)
            tt.write(ui.fit(i.build and ("Build " .. i.build) or "\169 Phoenix Software", w - 8))
        end,
    })
    local cc = tostring(i.host or ""):match("ComputerCraft ([%w%.%-]+)")
    local rows = {
        { "Computer", "#" .. i.id .. "  " .. (i.label or "(no name)") },
        { "Runs on", cc and ("CC " .. cc) or tostring(i.host) },
        { "Screen", i.width .. " x " .. i.height },
        { "Storage", human(i.free) .. " free of " .. human(i.capacity) },
        { "Uptime", uptime(i.uptime) },
        { "User", user .. (admin and " (admin)" or "") },
    }
    for n, row in ipairs(rows) do
        form:add(ui.label({ x = x, y = 5 + n, text = row[1], fg = colors.gray }))
        form:add(ui.label({ x = x + 10, y = 5 + n, w = w - 10, text = row[2] }))
    end
    form:add(ui.button({ x = x + 18, y = 12, text = "Licence", onClick = showLicence }))
    form:add(ui.button({ x = x, y = 13, text = "Report a problem", onClick = reportProblem }))
    if not admin then unlockButton(x, 12) end
    if admin then
        form:add(ui.button({ x = x, y = 12, text = "Rename computer", onClick = function()
            local name = ui.prompt(t, "Rename computer", "Computer name:", i.label or "")
            if name then
                local ok, err = phoenix.system.setLabel(name:match("%S") and name or nil)
                if not ok then ui.message(t, "Settings", err) end
                rebuild()
            end
        end }))
    end
end

-- Devices (CraftOS-PC only): add or remove pretend speakers and modems with a tap,
-- since a phone or tablet has no keyboard for the attach command.
local SIDES = { "top", "bottom", "left", "right", "front", "back" }
local devicesSel -- the side picked on the Devices page, kept when the page redraws
-- Live details about one attached device, as short lines.
local function describe(name)
    local out = {}
    local function add(l) out[#out + 1] = l end
    local kind = peripheral.getType(name)
    if phoenix.devices.nickname(name) then add(phoenix.devices.nickname(name) .. " (" .. name .. ")") end
    local function has(ty) return peripheral.hasType and peripheral.hasType(name, ty) end
    local function call(m, ...)
        local ok, a, b = pcall(peripheral.call, name, m, ...)
        if ok then return a, b end
    end
    if kind == "monitor" then
        local mw, mh = call("getSize")
        add((call("isColour") and "Advanced monitor" or "Monitor (no colour)") .. ", " .. tostring(mw) .. " x " .. tostring(mh))
        local d = phoenix.display.get()
        for _, m in ipairs(d) do if m.side == name then add("Phoenix uses it: " .. ({ off = "not used", mirror = "Mirror", extend = "Extend" })[m.mode] or "not used") end end
    elseif kind == "drive" then
        if call("hasAudio") then add("Music disc: " .. tostring(call("getAudioTitle")))
        elseif call("hasData") then
            local mount = call("getMountPath")
            add("Floppy: " .. (call("getDiskLabel") or "no name") .. " (/" .. tostring(mount) .. ")")
            if mount then add(human(fs.getFreeSpace(mount) or 0) .. " free") end
        else add("Disk drive, empty") end
    elseif kind == "speaker" then
        add("Speaker: plays at the system volume")
    elseif kind == "modem" then
        add(call("isWireless") and "Wireless modem" or "Wired modem")
        local remote = call("getNamesRemote")
        if type(remote) == "table" then add(#remote .. " devices on its network") end
    elseif kind == "printer" then
        add("Printer: paper " .. tostring(call("getPaperLevel")) .. ", ink " .. tostring(call("getInkLevel")))
    elseif kind == "computer" or kind == "turtle" then
        add((kind == "turtle" and "Turtle" or "Computer") .. " #" .. tostring(call("getID")) .. (call("getLabel") and (" " .. call("getLabel")) or ""))
        add(call("isOn") and "Switched on" or "Switched off")
    end
    if has("inventory") then
        local size, items = call("size"), call("list")
        if type(items) == "table" then
            local used, count, totals = 0, 0, {}
            for _, it in pairs(items) do
                used, count = used + 1, count + it.count
                local n = it.name:gsub("^.-:", ""):gsub("_", " ")
                totals[n] = (totals[n] or 0) + it.count
            end
            add("Storage: " .. used .. " of " .. tostring(size) .. " slots, " .. count .. " items")
            local top = {}
            for n, c in pairs(totals) do top[#top + 1] = { n, c } end
            table.sort(top, function(a, b) return a[2] > b[2] end)
            for i = 1, math.min(3, #top) do add("  " .. top[i][2] .. " x " .. top[i][1]) end
        end
    end
    if has("energy_storage") then
        local e, cap = call("getEnergy"), call("getEnergyCapacity")
        if e and cap and cap > 0 then add(("Energy: %d / %d FE (%d%%)"):format(e, cap, math.floor(e / cap * 100))) end
    end
    if has("fluid_storage") then
        local tanks = call("tanks")
        if type(tanks) == "table" then
            for _, tk in pairs(tanks) do add("Fluid: " .. tk.amount .. " mB " .. tk.name:gsub("^.-:", "")) end
        end
    end
    if #out == 0 then add(tostring(kind)) end
    return out
end

build[5] = function(x, w, h)
    heading(x, "Devices")
    -- what's attached (by side or over a wired network); dev builds in CraftOS-PC also
    -- list the empty sides, to add pretend devices to
    local names = peripheral.getNames()
    table.sort(names)
    local testing = periphemu and phoenix.dev
    if testing then
        for _, side in ipairs(SIDES) do
            if not peripheral.isPresent(side) then names[#names + 1] = side end
        end
    end
    if #names == 0 then
        form:add(ui.label({ x = x, y = 4, w = w, text = "Nothing attached.", fg = colors.gray }))
        for i, l in ipairs(ui.wrap("Put a monitor, disk drive, speaker, modem or chest next to the computer and it shows up here.", w)) do
            form:add(ui.label({ x = x, y = 5 + i, w = w, text = l, fg = colors.gray }))
        end
        return
    end
    local items = {}
    for _, n in ipairs(names) do
        local kind = peripheral.getType(n)
        local shown = phoenix.devices.name(n)
        items[#items + 1] = { text = " " .. shown .. (" "):rep(math.max(1, 10 - #shown)) .. (kind or "(empty)"), fg = kind and colors.black or colors.gray }
    end
    devicesSel = math.min(devicesSel or 1, #names)
    local lh = math.min(#names, 4)
    form:add(ui.list({ x = x, y = 4, w = w, h = lh, items = items, bg = colors.lightGray, sel = devicesSel,
        onSelect = function(_, i) devicesSel = i end }))
    -- details of the one picked, worked out each time the page is drawn (so they're live)
    local top = 4 + lh + 1
    local bottom = testing and h - 3 or h - 2 -- (the Rename or Unlock button goes underneath)
    form:add({
        x = x, y = top, w = w, h = bottom - top + 1, hit = function() return false end,
        draw = function(_, tt)
            local name = names[devicesSel]
            local lines = (name and peripheral.isPresent(name)) and describe(name) or { "Nothing on this side." }
            for i = 1, bottom - top + 1 do
                tt.setCursorPos(x, top + i - 1)
                tt.setBackgroundColour(colors.white)
                tt.setTextColour(i == 1 and colors.black or colors.gray)
                tt.write(ui.fit(lines[i] or "", w))
            end
        end,
    })
    -- give the picked device a name of its own
    if not admin then
        unlockButton(x, h - 1)
        return
    end
    form:add(ui.button({ x = x, y = testing and h - 2 or h - 1, text = "Rename", onClick = function()
        local name = names[devicesSel]
        if not name or not peripheral.isPresent(name) then return end
        local new = ui.prompt(t, "Rename " .. name, "Name (empty for " .. name .. "):", phoenix.devices.nickname(name) or "")
        if new then
            local ok, err = phoenix.devices.rename(name, new)
            if not ok then ui.message(t, "Settings", err) end
            rebuild()
        end
    end }))
    if not testing then return end
    -- CraftOS-PC: pretend devices, on the side picked (or the first free one)
    local function add(kind)
        local side = names[devicesSel]
        if not side or peripheral.isPresent(side) or not ({ top = 1, bottom = 1, left = 1, right = 1, front = 1, back = 1 })[side] then
            side = nil
            for _, s2 in ipairs(SIDES) do if not peripheral.isPresent(s2) then side = s2 break end end
        end
        if not side then ui.message(t, "Devices", "Every side has something on it already.") return end
        if not periphemu.create(side, kind) then ui.message(t, "Devices", "Couldn't add a " .. kind .. " on " .. side .. ".") end
        rebuild()
    end
    form:add(ui.button({ x = x, y = h - 1, text = "Add test device", onClick = function()
        local items2 = {}
        for _, k in ipairs({ "speaker", "modem", "monitor", "drive", "printer" }) do
            items2[#items2 + 1] = { k:sub(1, 1):upper() .. k:sub(2), function() add(k) end }
        end
        ui.contextMenu(t, x, h - 7, items2)
    end }))
    form:add(ui.button({ x = x + 18, y = h - 1, text = "Remove", onClick = function()
        local side = names[devicesSel]
        if side and peripheral.isPresent(side) then
            periphemu.remove(side)
            rebuild()
        end
    end }))
end

-- Display: what each attached monitor is used for (Off / Mirror / Extend / App).
local mirrorFit
-- Which monitor sizes (in blocks) show this screen mirrored with the least border.
-- CC works out a monitor's size in characters from its blocks and text size (see
-- ServerMonitor in CC: Tweaked); text sizes go in steps, so only some sizes fit well.
function mirrorFit()
    local i = phoenix.system.info()
    local W, H = i.width, i.height
    local good = {}
    for bx = 1, 8 do
        for by = 1, 6 do
            for s = 5, 0.5, -0.5 do
                local mw = math.floor((bx - 0.3125) / (s * 6 / 64) + 0.5)
                local mh = math.floor((by - 0.3125) / (s * 9 / 64) + 0.5)
                if mw >= W and mh >= H then
                    local fill = (W * H) / (mw * mh)
                    if fill >= 0.7 then good[#good + 1] = { bx = bx, by = by, s = s, fill = fill } end
                    break
                end
            end
        end
    end
    if #good == 0 then return nil end
    local function name(g) return g.bx .. "x" .. g.by end
    -- the closest fit, and the one with the biggest text
    table.sort(good, function(a, b)
        if a.fill ~= b.fill then return a.fill > b.fill end
        return a.bx * a.by < b.bx * b.by
    end)
    local small = good[1]
    local big = small
    for _, g in ipairs(good) do
        if g.s > big.s or (g.s == big.s and g.fill > big.fill) then big = g end
    end
    return name(small), name(big)
end

local MODES = { "off", "mirror", "extend" }
local MODE_NAME = { off = "Off", mirror = "Mirror", extend = "Extend" }
local MODE_TEXT = {
    off = "Not used.",
    mirror = "Shows this screen. Tap it like a touchscreen.",
    extend = "A second desktop. Send windows there with the arrow on their title bar.",
}
local displaySel, displayKeys
build[6] = function(x, w, h)
    heading(x, "Display")
    local mons = phoenix.display.get()
    if #mons == 0 then
        form:add(ui.label({ x = x, y = 4, w = w, text = "No monitors attached.", fg = colors.gray }))
        local lines = ui.wrap("Put an Advanced Monitor next to the computer and it shows up here.", w)
        for i, l in ipairs(lines) do form:add(ui.label({ x = x, y = 5 + i, w = w, text = l, fg = colors.gray })) end
        return
    end
    local items = {}
    for _, m in ipairs(mons) do
        local shown = phoenix.devices.name(m.side)
        local name = shown .. (" "):rep(math.max(1, 10 - #shown)) .. (m.colour and MODE_NAME[m.mode] or "Not colour")
        if m.copyOf then
            -- only one extended desktop per side: this one shows a copy of the other
            name = shown .. (" "):rep(math.max(1, 10 - #shown)) .. "Copy of " .. phoenix.devices.name(m.copyOf)
        elseif m.mode == "extend" then
            name = name .. " (" .. m.pos .. ")"
        end
        items[#items + 1] = { text = " " .. name, fg = m.colour and colors.black or colors.gray }
    end
    displaySel = math.min(displaySel or 1, #mons)
    local lh = math.min(#mons, 3)
    local list = form:add(ui.list({ x = x, y = 4, w = w - 11, h = lh, items = items, bg = colors.lightGray, sel = displaySel,
        onSelect = function(_, i) displaySel = i; displayKeys = true; rebuild() end }))
    -- once a monitor's been picked, the list keeps the keyboard so the arrow keys
    -- pick the next one (touchpads make the wheel a pain)
    if displayKeys then pageFocus = list end
    -- which monitor is which: each one shows its name for a moment
    form:add(ui.button({ x = x + w - 10, y = 4, text = "Identify", onClick = function() phoenix.display.identify() end }))
    local m = mons[displaySel]
    local y = 4 + lh + 1
    if not m.colour then
        form:add(ui.label({ x = x, y = y, w = w, text = "Phoenix needs an Advanced Monitor.", fg = colors.gray }))
        return
    end
    for i, l in ipairs(ui.wrap(MODE_TEXT[m.mode], w)) do
        if i <= 2 then form:add(ui.label({ x = x, y = y + i - 1, w = w, text = l, fg = colors.gray })) end
    end
    if m.mode == "mirror" then
        local best, big = mirrorFit()
        local tip = best and ("Best fit: " .. best .. " monitor" .. (big and big ~= best and (", or " .. big .. " for bigger text") or ""))
        if tip then
            for i, l in ipairs(ui.wrap(tip, w)) do
                if i <= 2 then form:add(ui.label({ x = x, y = y + 1 + i, w = w, text = l, fg = colors.blue })) end
            end
        end
    end
    if not admin and not phoenix.display.forAll() then
        unlockButton(x, h - 1)
        return
    end
    if admin then
        -- under the description (and the mirror tip), above the buttons
        local cy = math.min(y + (m.mode == "mirror" and 4 or 3), h - (m.mode == "extend" and 5 or 3))
        form:add(ui.checkbox({ x = x, y = cy, text = "Everyone can change these", value = phoenix.display.forAll(),
            onChange = function(_, v) phoenix.display.setForAll(v) end }))
    end
    local function set(c)
        local ok, err = phoenix.display.set(m.side, c)
        if not ok then ui.message(t, "Settings", err) end
        rebuild()
    end
    -- tap to step through the choices (big targets for touch screens)
    form:add(ui.button({ x = x, y = h - 1, text = "Use: " .. MODE_NAME[m.mode], onClick = function()
        local i = 1
        for n, mode in ipairs(MODES) do if mode == m.mode then i = n end end
        local nextMode = MODES[i % #MODES + 1]
        set({ mode = nextMode, pos = m.pos })
    end }))
    if m.mode == "extend" then
        form:add(ui.button({ x = x, y = h - 3, text = "Side: " .. (m.pos == "left" and "Left" or "Right"), onClick = function()
            set({ mode = m.mode, pos = m.pos == "left" and "right" or "left" })
        end }))
    end
end

local light = { [colors.white] = true, [colors.yellow] = true, [colors.lightGray] = true, [colors.lime] = true,
    [colors.pink] = true, [colors.lightBlue] = true, [colors.orange] = true }

build[2] = function(x)
    heading(x, "Personalise")
    local wallName -- the wallpaper picker's label, set further down
    form:add(ui.label({ x = x, y = 4, text = "Desktop colour" }))
    -- A two-row block of the sixteen colours; click one to use it.
    form:add({
        x = x, y = 5, w = 24, h = 2,
        hit = function(self, px, py) return px >= self.x and px < self.x + 24 and py >= self.y and py < self.y + 2 end,
        draw = function(self, tt)
            local current = phoenix.settings.get("desktop.colour", colors.cyan)
            for n = 0, 15 do
                local c = 2 ^ n
                tt.setCursorPos(self.x + (n % 8) * 3, self.y + math.floor(n / 8))
                tt.setBackgroundColor(c)
                tt.setTextColor(light[c] and colors.black or colors.white)
                tt.write(c == current and " \7 " or "   ")
            end
        end,
        click = function(self, _, px, py)
            phoenix.settings.set("desktop.colour", 2 ^ (math.floor((px - self.x) / 3) + (py - self.y) * 8))
            -- picking a colour means a plain colour desktop
            phoenix.settings.set("desktop.wallpaper", "solid")
            if wallName then wallName.text = "Solid colour" end
        end,
    })
    -- Wallpaper: step through the built-in pictures with the arrows.
    local walls = phoenix.wallpapers()
    local current = phoenix.settings.get("desktop.wallpaper", "logo")
    local idx = 1
    for i, wp in ipairs(walls) do if wp.id == current then idx = i end end
    form:add(ui.label({ x = x, y = 8, text = "Wallpaper" }))
    wallName = form:add(ui.label({ x = x + 4, y = 9, w = 16, text = walls[idx].name, align = "centre" }))
    local function step(d)
        for i, wp in ipairs(walls) do -- the colour grid may have changed it to solid
            if wp.id == phoenix.settings.get("desktop.wallpaper", "logo") then idx = i end
        end
        idx = (idx - 1 + d) % #walls + 1
        wallName.text = walls[idx].name
        phoenix.settings.set("desktop.wallpaper", walls[idx].id)
    end
    form:add(ui.button({ x = x, y = 9, text = "<", onClick = function() step(-1) end }))
    form:add(ui.button({ x = x + 21, y = 9, text = ">", onClick = function() step(1) end }))
    form:add(ui.checkbox({
        x = x, y = 11, text = "Real-world clock",
        value = phoenix.settings.get("clock.mode", "game") == "real",
        onChange = function(_, v) phoenix.settings.set("clock.mode", v and "real" or "game") end,
    }))
    -- Big screen layout: taller taskbar and bigger icons. Auto turns it on for
    -- screens bigger than a standard advanced computer.
    local modes = { auto = "Auto", on = "On", off = "Off" }
    local order = { auto = "on", on = "off", off = "auto" }
    form:add(ui.label({ x = x, y = 13, text = "Big screen" }))
    local btn
    btn = form:add(ui.button({
        x = x + 11, y = 13, text = " " .. modes[phoenix.settings.get("display.big", "auto")] .. " ",
        onClick = function()
            local next = order[phoenix.settings.get("display.big", "auto")] or "auto"
            phoenix.settings.set("display.big", next)
            btn.text = " " .. modes[next] .. " "
        end,
    }))
end

build[3] = function(x, w, h)
    heading(x, "Users")
    local users = phoenix.users.list()
    local items = {}
    local me
    for _, u in ipairs(users) do
        if u.name == user then me = u end
        local note = u.mustChange and "  (password reset)" or (u.noPassword and "  (no password)" or "")
        items[#items + 1] = " " .. u.name .. (u.admin and " (admin)" or "") .. note
    end
    local list = form:add(ui.list({ x = x, y = 4, w = w, h = math.max(2, h - (admin and 10 or 7)), items = items, bg = colors.lightGray }))
    local y = h - 1
    form:add(ui.button({ x = x, y = y, text = "Password", onClick = function()
        -- an administrator with someone else picked resets theirs
        local picked = users[list.sel]
        if admin and picked and picked.name ~= user then
            local temp = ui.prompt(t, "Reset password", "Temporary password for " .. picked.name
                .. " (tell them it: they'll choose their own when they sign in):", "", "\7")
            if temp then
                local ok, err = phoenix.users.resetPassword(picked.name, temp)
                if not ok then ui.message(t, "Settings", err) end
                rebuild()
            end
            return
        end
        local old = ""
        if not (me and me.noPassword) then
            old = ui.prompt(t, "Change password", "Current password:", "", "\7")
            if not old then return end
        end
        local new = ui.prompt(t, "Change password", "New password (blank for none):", "", "\7")
        if not new then return end
        if ui.prompt(t, "Change password", "New password again:", "", "\7") ~= new then
            ui.message(t, "Settings", "The passwords didn't match.")
            return
        end
        local ok, err = phoenix.users.setPassword(user, new, old)
        ui.message(t, "Settings", ok and (new == "" and "Password removed. You'll sign in with a tap." or "Password changed.") or err)
        rebuild()
    end }))
    if not admin then unlockButton(x + 11, y) end
    if admin then
        form:add(ui.button({ x = x + 11, y = y, text = "Add", onClick = function()
            local name = ui.prompt(t, "Add user", "Username:")
            if not name then return end
            name = name:lower():gsub("%s", "")
            local pass = ui.prompt(t, "Add user", "Password for " .. name .. " (blank for none):", "", "\7")
            if not pass then return end
            local makeAdmin = ui.message(t, "Add user", "Make " .. name .. " an administrator?", { "No", "Yes" }) == 2
            local ok, err = phoenix.users.add(name, pass, makeAdmin)
            if not ok then ui.message(t, "Settings", err) end
            rebuild()
        end }))
        -- The sign-in screen (/etc/login.cfg): everyone's tiles or a username box,
        -- and whether there's a guest account
        local function loginCfg()
            local f = fs.open("/etc/login.cfg", "r")
            local cfg = f and textutils.unserialize(f.readAll() or "") or {}
            if f then f.close() end
            return type(cfg) == "table" and cfg or {}
        end
        local function saveLoginCfg(cfg)
            local f = fs.open("/etc/login.cfg", "w")
            if f then
                f.write(textutils.serialize(cfg))
                f.close()
            end
        end
        form:add(ui.label({ x = x, y = y - 3, text = "Sign-in screen", fg = colors.gray }))
        local styleBtn
        styleBtn = form:add(ui.button({ x = x + 15, y = y - 3, text = loginCfg().style == "text" and "Username box" or "User tiles", onClick = function()
            local cfg = loginCfg()
            cfg.style = cfg.style == "text" and "profiles" or "text"
            saveLoginCfg(cfg)
            styleBtn.text = cfg.style == "text" and "Username box" or "User tiles"
        end }))
        form:add(ui.checkbox({
            x = x, y = y - 2, text = "Guest account",
            value = loginCfg().guest == true,
            onChange = function(_, v)
                local cfg = loginCfg()
                cfg.guest = v or nil
                saveLoginCfg(cfg)
            end,
        }))
        form:add(ui.button({ x = x + 17, y = y, text = "Remove", onClick = function()
            local u = users[list.sel]
            if not u then return end
            if ui.message(t, "Remove user", "Remove " .. u.name .. "? Their files are kept.", { "Remove", "Cancel" }) == 1 then
                local ok, err = phoenix.users.remove(u.name)
                if not ok then ui.message(t, "Settings", err) end
                rebuild()
            end
        end }))
    end
end

local update = require("update")
local found, upStatus -- last check result, kept while you flick between pages

local status -- the Updates page's status line, while it's showing

local function say(text)
    upStatus = text
    if status then status.text = text end
    form:draw()
end

local function doCheck()
    pcall(phoenix.checkApps) -- app updates pop up by themselves if there are any
    say("Checking...")
    local info, err = update.check()
    found = info
    if not info then say(err)
    elseif info.available then say("An update is available.")
    else say("Phoenix OS is up to date.") end
    rebuild()
end

local function doInstall(repair)
    if repair then
        -- Repair: the newest version again, every file, whatever's installed
        say("Checking...")
        local info, err = update.check()
        if not info then say(err) return end
        info.full = true
        if ui.message(t, "Repair Phoenix OS",
            "Every Phoenix OS file is downloaded again and put back as it should be. Use this if something's "
            .. "broken, or system files were edited. Accounts, settings and your files are kept.\n\n"
            .. "Your computer will need to restart afterwards.", { "Repair", "Cancel" }) ~= 1 then
            say("")
            return
        end
        found = info
    else
        if not (found and found.available) then return end
        local want = update.changed(found)
        local answer = ui.message(t, "Update Phoenix OS",
            "Phoenix OS " .. update.describe(found) .. " will be downloaded and installed ("
            .. #want .. " of " .. #found.files .. " files have changed).\n\n"
            .. "Your computer will need to restart afterwards, so save your work first.",
            { "Update", "Cancel" })
        if answer ~= 1 then return end
    end
    local ok, err = update.install(found, function(done, total)
        say(("Downloading %d of %d..."):format(done, total))
    end)
    if not ok then say(err) return end
    found = nil
    -- The new files are in place; they take over at the next restart.
    if ui.message(t, "Restart required", "The update is installed. Restart now to finish updating?",
        { "Restart now", "Later" }) == 1 then
        say("Restarting...")
        sleep(0.5)
        phoenix.power.reboot()
    else
        say("Restart to finish updating.")
        rebuild()
    end
end

build[4] = function(x, w, h)
    heading(x, "Updates")
    local mine = update.installed()
    form:add(ui.label({ x = x, y = 4, text = "Installed", fg = colors.gray }))
    form:add(ui.label({ x = x + 10, y = 4, w = w - 10, text = update.describe(mine) }))
    if phoenix.dev then -- development builds can follow another branch
        form:add(ui.label({ x = x, y = 5, text = "Branch", fg = colors.gray }))
        form:add(ui.label({ x = x + 10, y = 5, w = w - 10, text = update.getBranch() }))
    end
    if update.when(mine) then
        form:add(ui.label({ x = x, y = 6, text = "Built", fg = colors.gray }))
        form:add(ui.label({ x = x + 10, y = 6, w = w - 10, text = update.when(mine) }))
    end
    status = form:add(ui.label({ x = x, y = 7, w = w, text = upStatus or "", fg = colors.blue }))
    form:add(ui.button({ x = x + w - 12, y = 4, text = "What's new", onClick = function() phoenix.launch("whatsnew") end }))
    local detail = form:add(ui.label({ x = x, y = 8, w = w, text = "", fg = colors.gray }))
    if found and found.available then
        detail.text = "New: " .. update.describe(found) .. (update.when(found) and (", " .. update.when(found)) or "")
    end
    if not admin then
        unlockButton(x, h - 1)
        return
    end
    -- how the last background check went
    -- worked out each time it's drawn, so it keeps up while the page is open
    form:add({
        x = x, y = 11, w = w, h = 1, hit = function() return false end,
        draw = function(_, tt)
            local last = phoenix.updateStatus()
            if not last then return end
            local mins = math.floor((os.epoch("utc") - last.at) / 60000)
            local when = mins < 1 and "now" or (mins .. "m ago")
            tt.setCursorPos(x, 11)
            tt.setBackgroundColour(colors.white)
            tt.setTextColour(colors.gray)
            tt.write(ui.fit("Checked " .. when .. ": " .. last.text, w))
        end,
    })
    form:add(ui.checkbox({
        x = x, y = 10, text = "Check automatically",
        value = phoenix.settings.get("update.auto", true) ~= false,
        onChange = function(_, v) phoenix.settings.set("update.auto", v) end,
    }))
    form:add(ui.button({ x = x, y = h - 1, text = "Check", onClick = doCheck }))
    form:add(ui.button({ x = x + 8, y = h - 1, text = "Update", bg = colors.blue, fg = colors.white,
        disabled = not (found and found.available), onClick = function() doInstall() end }))
    form:add(ui.button({ x = x + w - 8, y = 5, text = "Repair", onClick = function() doInstall(true) end }))
    if phoenix.dev then form:add(ui.button({ x = x + 17, y = h - 1, text = "Branch", onClick = function()
        local b = ui.prompt(t, "Update branch", "Branch to update from (normally main):", update.getBranch())
        if b and b:match("%S") then
            local ok, err = update.setBranch(b:gsub("%s", ""))
            if not ok then ui.message(t, "Settings", err) end
            found, upStatus = nil, nil
            rebuild()
        end
    end })) end
end

-- Security (admins only): whether F8 at start-up can get into the recovery shell.
build[8] = function(x, w, h)
    heading(x, "Security")
    local on = phoenix.system.recovery()
    local box
    box = form:add(ui.checkbox({
        x = x, y = 4, text = "Recovery at start-up", value = on,
        onChange = function(_, v)
            if not v then
                local pick = ui.message(t, "Turn off recovery?",
                    "Nobody will be able to press F8 at start-up to get into CraftOS, you included. " ..
                    "If Phoenix OS ever stops starting, there won't be a way in to fix it.",
                    { "Turn off", "Cancel" })
                if pick ~= 1 then box.value = true; rebuild() return end
            end
            local ok, err = phoenix.system.setRecovery(v)
            if not ok then ui.message(t, "Settings", err) end
            rebuild()
        end,
    }))
    local text = on
        and "F8 at start-up opens the recovery shell. An administrator has to sign in to use it."
        or "Recovery is off. F8 at start-up does nothing."
    local lines = ui.wrap(text, w - 4)
    for n, line in ipairs(lines) do form:add(ui.label({ x = x + 4, y = 5 + n, w = w - 4, text = line, fg = colors.gray })) end
end

-- Sharing: whether nearby Phoenix computers can send this user files.
build[9] = function(x, w, h)
    heading(x, "Sharing")
    local st = phoenix.share.status()
    form:add(ui.checkbox({
        x = x, y = 4, text = "Receive files", value = st.receiving,
        onChange = function(_, v) phoenix.share.setReceiving(v) rebuild() end,
    }))
    local text = st.receiving
        and "Nearby Phoenix computers can offer you files. You accept or decline each one; they go in Downloads."
        or "Nobody can send you files. You can still send them."
    local y = 6
    for _, line in ipairs(ui.wrap(text, w)) do
        form:add(ui.label({ x = x, y = y, w = w, text = line, fg = colors.gray }))
        y = y + 1
    end
    y = y + 1
    form:add(ui.label({ x = x, y = y, w = w, text = "Shows as: " .. st.name }))
    form:add(ui.label({ x = x, y = y + 1, w = w,
        text = st.modem and "Modem: attached" or "Modem: none (needs a wireless modem)", fg = st.modem and colors.green or colors.red }))
    form:add(ui.label({ x = x, y = y + 2, w = w, text = "Up to " .. math.floor(st.max / 1024) .. " KB at a time", fg = colors.gray }))
end

rebuild = function()
    local w, h = t.getSize()
    form:clear()
    status = nil
    form.paint = function()
        t.setBackgroundColor(colors.lightGray)
        for y = 1, h do
            t.setCursorPos(1, y)
            t.write((" "):rep(NAV))
        end
    end
    local items = {}
    for i, name in ipairs(pages) do items[i] = " " .. name end
    local nav = form:add(ui.list({ x = 1, y = 2, w = NAV, h = #pages, items = items, sel = page, bg = colors.lightGray,
        onSelect = function(_, i)
            if i ~= page then page = i; displayKeys = nil; rebuild() end
        end }))
    pageFocus = nil
    build[({ About = 1, Personalise = 2, Users = 3, Updates = 4, Devices = 5, Display = 6, Storage = 7, Security = 8, Sharing = 9 })[pages[page]]](NAV + 3, w - NAV - 4, h)
    form:setFocus(pageFocus or nav)
end

form.onResize = rebuild
rebuild()
if startWith == "update" and admin then
    -- Opened from the "Update available" notification: check, then offer to install.
    form:draw()
    doCheck()
    doInstall()
end
-- redraw every few seconds, so "Checked 2m ago" stays right while Settings is open
local tick = os.startTimer(5)
form.onEvent = function(ev, id)
    if ev == "timer" and id == tick then tick = os.startTimer(5) end
end
ui.run(form)
