-- Phoenix OS desktop: wallpaper, desktop icons, the taskbar and the Start menu.
local sys = sys
local theme = sys.theme
local D = { icons = {}, selected = nil, clock = "", tray = {} }
local rows = {}
local barMap = {}
local generation = 0
local lastIconClick
local START = " Phoenix "
local START_BIG = "  Phoenix  "
local function big() return sys.wm.big end
local function menuWidth() return big() and 28 or 22 end

local lightColours = {
    [colors.white] = true, [colors.yellow] = true, [colors.lightGray] = true, [colors.lime] = true,
    [colors.pink] = true, [colors.lightBlue] = true, [colors.orange] = true,
}

local function hexOf(c) return sys.wm.hexOf[c] end

-- Pictures for desktop shortcuts: a folder, and a page for files.
local FOLDER_ICON = { { "\131\131\131\131", "11__", "4444" }, { "\143\143\143\143", "4444", "____" } }
local DOC_ICON = { { "\157\140\147\129", "0088", "8800" }, { "\143\143\143\143", "0000", "____" } }
-- Big-screen (6x3) versions, and a plain window picture for programs without an icon.
local FOLDER_BIG = { { "\131\131\131\131\131\131", "111___", "444444" }, { "\128\128\128\128\128\128", "444444", "444444" }, { "\143\143\143\143\143\143", "444444", "______" } }
local DOC_BIG = { { "\156\140\140\140\140\131", "000008", "888880" }, { "\136\140\140\132\128\128", "888800", "000000" }, { "\143\143\143\143\143\143", "000000", "______" } }
local APP_ICON = { { "\131\131\131\131", "bbbb", "0000" }, { "\143\143\143\143", "0000", "____" } }
local APP_BIG = { { "\131\131\131\131\131\131", "bbbbbb", "000000" }, { "\128\128\128\128\128\128", "000000", "000000" }, { "\143\143\143\143\143\143", "000000", "______" } }

-- The icon to draw for an app: its own, else a letter tile made from its name.
local builtinIcons
local function appIcon(app, wantBig)
    if wantBig and app.iconBig then return app.iconBig end
    if app.icon then return app.icon end -- a big screen makes do with the small one
    if not builtinIcons then
        local ok, lib = pcall(dofile, "/lib/icons.lua")
        builtinIcons = ok and lib or false
    end
    if not builtinIcons then return wantBig and APP_BIG or APP_ICON end
    local small, big = builtinIcons.letter(app.name)
    return wantBig and big or small
end

------------------------------------------------------------------ pinned programs
-- Programs pinned to the taskbar, per user: the setting "taskbar.pins", app ids
-- separated by commas.
local function pins()
    local out = {}
    local K = sys.kernel
    -- Nothing is pinned to start with on a standard screen, where the taskbar is tight.
    for id in tostring(K.getSetting("taskbar.pins", big() and "files" or "")):gmatch("[^,]+") do
        if K.apps[id] then out[#out + 1] = id end
    end
    return out
end

local function isPinned(id)
    for _, p in ipairs(pins()) do if p == id then return true end end
    return false
end

local function setPinned(id, on)
    local list = {}
    for _, p in ipairs(pins()) do if p ~= id then list[#list + 1] = p end end
    if on then list[#list + 1] = id end
    sys.kernel.setSetting("taskbar.pins", table.concat(list, ","))
    sys.wm.dirty = true
end

-- Which programs have a desktop icon: the app's own choice (desktop = false keeps
-- Settings, Shell and the like off), changed per user from right-click menus
-- ("desktop.show" / "desktop.hide", app ids separated by commas).
local onDesktop
local function idList(key)
    local out = {}
    for id in tostring(sys.kernel.getSetting(key, "")):gmatch("[^,]+") do out[id] = true end
    return out
end

local function setIdList(key, set)
    local ids = {}
    for id in pairs(set) do ids[#ids + 1] = id end
    table.sort(ids)
    sys.kernel.setSetting(key, table.concat(ids, ","))
end

local function onDesktopImpl(app)
    if idList("desktop.hide")[app.id] then return false end
    if idList("desktop.show")[app.id] then return true end
    return app.desktop ~= false
end

onDesktop = onDesktopImpl

local function setOnDesktop(id, on)
    local show, hide = idList("desktop.show"), idList("desktop.hide")
    show[id], hide[id] = on or nil, (not on) or nil
    setIdList("desktop.show", show)
    setIdList("desktop.hide", hide)
end

-- Icon colours against a background: "_" shows the background through, and any
-- part the same colour as the background is swapped for one that stands out
-- (a grey bin on a grey desktop would vanish otherwise).
local function iconColours(colours, against, fill)
    local swap = against == "f" and "7" or "f"
    return (colours:gsub(".", function(c)
        if c == "_" then return fill or against end
        if c == against then return swap end
        return c
    end))
end

local function put(y, x, t, f, b)
    local r = rows[y]
    if not r then return end
    local n = #t
    r[1] = r[1]:sub(1, x - 1) .. t .. r[1]:sub(x + n)
    r[2] = r[2]:sub(1, x - 1) .. f .. r[2]:sub(x + n)
    r[3] = r[3]:sub(1, x - 1) .. b .. r[3]:sub(x + n)
end

local function clockText()
    if sys.kernel.getSetting("clock.mode", "game") == "real" then return os.date("%H:%M") end
    return textutils.formatTime(os.time(), true)
end

-- Rebuild the wallpaper and icon layer (rows 1 to H-1).
local function build()
    local W, H = sys.wm.size()
    local colour = sys.kernel.getSetting("desktop.colour", theme.desktop)
    if not hexOf(colour) then colour = theme.desktop end
    local bg = hexOf(colour)
    local label = hexOf(lightColours[colour] and colors.black or colors.white)
    rows = {}
    -- A wallpaper picture, or the plain colour. cellBg gives the colour behind any
    -- character, so icons and labels can blend into the picture.
    local wpRows, wpBase
    local wp = sys.kernel.getSetting("desktop.wallpaper", "logo")
    if wp ~= "solid" then wpRows, wpBase = sys.wallpaper.render(wp, W, H) end
    for y = 1, H do
        local r = wpRows and wpRows[y]
        rows[y] = r and { r[1], r[2], r[3] } or { (" "):rep(W), label:rep(W), bg:rep(W) }
    end
    local function cellBg(x, y)
        local b = wpBase and wpBase[y] and wpBase[y][x]
        return b or bg
    end
    -- Text on the wallpaper: a strip of the picture's own colour behind it, in black or white.
    local function putText(y, x, text)
        if not wpBase then
            put(y, x, text, label:rep(#text), bg:rep(#text))
            return
        end
        local strip = cellBg(x + math.floor(#text / 2), y)
        local ink = lightColours[2 ^ tonumber(strip, 16)] and "f" or "0"
        put(y, x, text, ink:rep(#text), strip:rep(#text))
    end
    -- An icon row, with its see-through parts showing the colour behind each character.
    local highlight -- while drawing a selected icon: the colour of the box behind it
    local function putIcon(y, x, part)
        local f, b = {}, {}
        for i = 1, #part[1] do
            -- on a picture the icon keeps its own colours (a white page stays white on a white cloud)
            local under = highlight or cellBg(x + i - 1, y)
            local fc, bc = part[2]:sub(i, i), part[3]:sub(i, i)
            if wpBase then
                -- dark parts that match a dark picture still swap, so a black Shell icon shows on a night sky
                local function pick(c)
                    if c == "_" then return under end
                    if c == under and (c == "f" or c == "7") then return c == "f" and "7" or "f" end
                    return c
                end
                f[i], b[i] = pick(fc), pick(bc)
            else
                f[i], b[i] = iconColours(fc, under), iconColours(bc, under)
            end
        end
        put(y, x, part[1], table.concat(f), table.concat(b))
    end

    local D_ = select(1, sys.wm.desk())
    local mark = "Phoenix OS " .. sys.edition
    if wpBase then
        putText(D_ - 1, W - #mark, mark)
    else
        local markFg = colour == theme.desktop and hexOf(theme.desktopText) or label
        put(D_ - 1, W - #mark, mark, markFg:rep(#mark), bg:rep(#mark))
    end

    D.icons = {}
    local isBig = big()
    -- tile: label width, icon width/height, steps between tiles
    local lw, iw, ih, sx, sy = 8, 4, 2, 10, 4
    if isBig then lw, iw, ih, sx, sy = 11, 6, 3, 13, 5 end
    -- The desktop is a grid of spots; icons go where the user dragged them (saved as
    -- "desktop.layout" = { [key] = "col,line" }) and the rest fill the first free spots,
    -- top to bottom, left to right.
    local lines = math.max(1, math.floor((D_ - 2 - ih) / sy) + 1)
    local cols = math.max(1, math.floor((W - 1 - lw) / sx) + 1)
    D.grid = { lw = lw, ih = ih, sx = sx, sy = sy, cols = cols, lines = lines }
    local entries = {}
    local function place(entry) entries[#entries + 1] = entry end
    local function drawAt(entry, col, line)
        local x, y = 2 + col * sx, 2 + line * sy
        local icon = entry.icon
        local ix = x + math.floor((lw - #(icon[1][1])) / 2)
        local selected = D.selected == entry.key
        -- selected: a light blue box behind the whole tile, icon and name, like Windows
        local box = hexOf(colors.lightBlue)
        if selected then
            for r = 0, ih - 1 do put(y + r, x, (" "):rep(lw), box:rep(lw), box:rep(lw)) end
            highlight = box
        end
        for i = 1, #icon do
            local part = icon[i]
            if type(part) == "table" then putIcon(y + i - 1, ix, part) end
        end
        highlight = nil
        -- too long for the tile: cut short with ".." so it's clear there's more
        local name = entry.name
        if #name > lw then
            -- whole words if they fit ("Recycle Bin" -> "Recycle"), else ".."
            local cut = name:sub(1, lw + 1):match("^(.*%S)%s")
            if cut and #cut <= lw and #cut >= math.ceil(lw / 2) then name = cut
            else name = name:sub(1, math.max(1, lw - 2)) .. ".." end
        end
        local pad = math.floor((lw - #name) / 2)
        local text = (" "):rep(pad) .. name .. (" "):rep(lw - #name - pad)
        if selected then
            put(y + ih, x, text, ("f"):rep(lw), box:rep(lw))
        elseif wpBase then
            -- on a picture, only the name itself gets a strip behind it
            local trimmed = " " .. name .. " "
            putText(y + ih, x + pad - 1 + (pad == 0 and 1 or 0), pad == 0 and name or trimmed)
        else
            put(y + ih, x, text, label:rep(lw), bg:rep(lw))
        end
        entry.x, entry.y, entry.w, entry.h, entry.col, entry.line = x, y, lw, ih + 1, col, line
        D.icons[#D.icons + 1] = entry
    end
    local K = sys.kernel
    for _, app in ipairs(K.appOrder) do
        if app.icon and onDesktop(app) then
            -- a long name can give a shorter one for its desktop label (short = "Store")
            local label = (#app.name > lw and type(app.short) == "string") and app.short or app.name
            place({ key = "app:" .. app.id, name = label, icon = appIcon(app, isBig), app = app.id })
        end
    end
    -- everything in the user's Desktop folder (/usr/<name>/desktop): shortcuts, and
    -- plain files and folders too, like Windows
    local s = K.session
    local folder = s and ("/usr/" .. s.name .. "/desktop")
    if folder and fs.isDir(folder) then
        local names = fs.list(folder)
        table.sort(names, function(a, b) return a:lower() < b:lower() end)
        D.folderSeen = folder .. "|" .. table.concat(names, "|")
        for _, file in ipairs(names) do
            if not file:match("%.lnk$") then
                local path = folder .. "/" .. file
                local dir = fs.isDir(path)
                local icon = dir and (isBig and FOLDER_BIG or FOLDER_ICON) or (isBig and DOC_BIG or DOC_ICON)
                place({ key = "file:" .. path, name = file, icon = icon, file = path })
            elseif file:match("%.lnk$") then
                local path = folder .. "/" .. file
                local link = K.readShortcut(path)
                local icon = isBig and DOC_BIG or DOC_ICON
                if link and link.app and K.apps[link.app] then
                    icon = appIcon(K.apps[link.app], isBig)
                elseif link and link.target and fs.isDir(link.target) then
                    icon = isBig and FOLDER_BIG or FOLDER_ICON
                end
                place({ key = "lnk:" .. path, name = (link and link.name) or file:sub(1, -5), icon = icon, shortcut = path })
            end
        end
    end
    -- lay them out
    local layout = K.getSetting("desktop.layout", {})
    if type(layout) ~= "table" then layout = {} end
    local taken, spot = {}, {}
    local function free(c, l) return c >= 0 and c < cols and l >= 0 and l < lines and not taken[c .. "," .. l] end
    -- the one being dragged goes under the pointer; its old spot is free
    local moving = D.dragging and D.dragging.col and D.dragging.key
    local order = {}
    for _, e in ipairs(entries) do
        if e.key == moving then table.insert(order, 1, e) else order[#order + 1] = e end
    end
    for _, e in ipairs(order) do
        local c, l
        if e.key == moving then
            c, l = D.dragging.col, D.dragging.line
        else
            local saved = layout[e.key] or (D.dragging and D.dragging.snapshot and D.dragging.snapshot[e.key])
            if type(saved) == "string" then c, l = saved:match("^(%d+),(%d+)$") c, l = tonumber(c), tonumber(l) end
            -- sitting where the dragged icon is going: swap into the spot it came from
            if moving and c == D.dragging.col and l == D.dragging.line and D.dragging.from then
                c, l = D.dragging.from:match("^(%d+),(%d+)$")
                c, l = tonumber(c), tonumber(l)
            end
        end
        if c and free(c, l) then spot[e] = { c, l }; taken[c .. "," .. l] = true end
    end
    for _, e in ipairs(entries) do
        if not spot[e] then
            for c = 0, cols - 1 do
                for l = 0, lines - 1 do
                    if not spot[e] and free(c, l) then spot[e] = { c, l }; taken[c .. "," .. l] = true end
                end
            end
        end
        if spot[e] then drawAt(e, spot[e][1], spot[e][2]) end
    end
end

function D.refresh()
    build()
    sys.wm.dirty = true
end

function D.row(y)
    local r = rows[y]
    return r[1], r[2], r[3]
end

------------------------------------------------------------------ tray
-- Little status icons next to the clock: network (a modem is attached) and sound
-- (a speaker is attached). White when there, grey when not. Click one for details.
local function scanTray()
    local modems, speakers, printers = {}, {}, 0
    for _, side in ipairs(peripheral.getNames()) do
        local kind = peripheral.getType(side)
        if kind == "printer" then printers = printers + 1 end
        if kind == "modem" then
            local wireless = false
            pcall(function() wireless = peripheral.call(side, "isWireless") end)
            modems[#modems + 1] = { side = side, wireless = wireless }
        elseif kind == "speaker" then
            speakers[#speakers + 1] = side
        end
    end
    D.tray = {
        { id = "notes", char = "\4" },
        { id = "net", char = "\29", on = #modems > 0, modems = modems },
        { id = "sound", char = "\14", on = #speakers > 0, speakers = speakers },
    }
    -- a printer (on a side or a cable network): grey when idle, white while printing,
    -- orange if a job is stuck (out of paper or ink). Click it for the print queue.
    local queue = sys.kernel.printQueue or {}
    if #queue > 0 or printers > 0 then
        local stuck = #queue > 0 and queue[1].status and not queue[1].status:match("^Printing") and queue[1].status ~= "Waiting"
        table.insert(D.tray, 2, { id = "print", char = "\20", on = #queue > 0, stuck = stuck })
    end
end

function D.refreshTray()
    scanTray()
    sys.wm.dirty = true
end

local function trayDetails(item)
    local lines = {}
    if item.id == "net" then
        if #item.modems == 0 then
            lines[#lines + 1] = "No modem attached. Put one on any side to join a network."
        else
            for _, m in ipairs(item.modems) do
                lines[#lines + 1] = (m.wireless and "Wireless" or "Wired") .. " modem on " .. m.side .. "."
            end
        end
        lines[#lines + 1] = http and "Internet (http) is on." or "Internet (http) is off on this server."
        sys.wm.notify({ title = "Network", text = table.concat(lines, " "), noLog = true })
    else
        if #item.speakers == 0 then
            lines[#lines + 1] = "No speaker attached."
        else
            lines[#lines + 1] = "Speaker on " .. table.concat(item.speakers, ", ") .. "."
        end
        sys.wm.notify({ title = "Sound", text = table.concat(lines, " "), noLog = true })
    end
end

-- The notification centre: everything that's popped up since signing in.
local function notifications()
    local WM = sys.wm
    WM.unread = 0
    WM.dirty = true
    local ui = sys.ui
    sys.kernel.privileged(sys.kernel.spawn, {
        name = "Notifications", system = true,
        window = { title = "Notifications", w = 40, h = 14 },
        fn = function()
            local t = term.current()
            local form = ui.form(t, { bg = colors.white })
            local area
            local function fill()
                local w = t.getSize()
                local lines = {}
                if #WM.log == 0 then lines[1] = "Nothing yet. Messages that pop up show here." end
                for _, n in ipairs(WM.log) do
                    lines[#lines + 1] = os.date("%H:%M", math.floor(n.time / 1000)) .. "  " .. n.title
                    for _, l in ipairs(ui.wrap(n.text, w - 4)) do lines[#lines + 1] = "  " .. l end
                    lines[#lines + 1] = ""
                end
                area.lines, area.sy = lines, 0
            end
            local function layout()
                local w, h = t.getSize()
                form:clear()
                area = form:add(ui.textarea({ x = 2, y = 2, w = w - 2, h = h - 4, readonly = true, lines = {} }))
                fill()
                form:add(ui.button({ x = w - 11, y = h - 1, w = 11, text = "Clear all", focusable = false,
                    onClick = function() WM.log = {} fill() end }))
                form:add(ui.button({ x = 2, y = h - 1, w = 7, text = "Close", focusable = false,
                    onClick = function() form.done = true end }))
            end
            form.onResize = layout
            layout()
            ui.run(form)
        end,
    })
end

local function clockDetails()
    local real = os.date("%A %d %B %Y, %H:%M")
    local game = "Day " .. os.day() .. ", " .. textutils.formatTime(os.time(), true)
    sys.wm.notify({ title = "Date and time", text = real .. ". In game: " .. game .. ".", noLog = true })
end

------------------------------------------------------------------ taskbar
-- The taskbar is one row on a standard screen and three on a big one (text on
-- the middle row). Returns { { text, fg, bg }, ... }, one entry per row.
function D.taskbar(rowsN)
    rowsN = rowsN or 1
    local mid = rowsN == 3 and 2 or 1
    local W = sys.wm.size()
    local WM = sys.wm
    local K = sys.kernel
    local isBig = rowsN > 1
    local bar, text = hexOf(theme.taskbar), hexOf(theme.taskbarText)
    local R = {}
    for r = 1, rowsN do R[r] = { "", "", "" } end
    local width = 0
    -- Add a piece of the bar: seg(r) gives its text and colours for row r.
    local function add(w, seg)
        for r = 1, rowsN do
            local t, f, b = seg(r)
            R[r][1], R[r][2], R[r][3] = R[r][1] .. t, R[r][2] .. f, R[r][3] .. b
        end
        width = width + w
    end
    -- A piece with text on the middle row and the same colours above and below.
    local function plain(t, f, b)
        add(#t, function(r)
            if r == mid then return t, f, b end
            -- keep separator characters going the full height of the bar
            return (t:gsub("[^\149]", " ")), f, b
        end)
    end
    barMap = {}

    local startText = isBig and START_BIG or START
    local open = WM.popup ~= nil and WM.popup.start == true
    plain(startText, hexOf(open and theme.start or theme.startText):rep(#startText),
        hexOf(open and theme.startText or theme.start):rep(#startText))

    -- Programs, Windows-style: one button per program with its icon (a letter on the
    -- program's colour on a one-row taskbar). Pinned ones stay put; anything open gets
    -- a mark under it, brighter for the window you're in. Several windows of the same
    -- program share one button: tapping it lists them.
    local groups, byKey = {}, {}
    local function group(key, app)
        if not byKey[key] then
            byKey[key] = { key = key, app = app, wins = {} }
            groups[#groups + 1] = byKey[key]
        end
        return byKey[key]
    end
    for _, id in ipairs(pins()) do group("app:" .. id, id).pinned = true end
    local wins = {}
    for _, win in ipairs(WM.stack) do
        if not win.noTaskbar then wins[#wins + 1] = win end
    end
    table.sort(wins, function(a, c) return a.id < c.id end)
    for _, win in ipairs(wins) do
        local id = win.proc and win.proc.app
        local g = (id and K.apps[id]) and group("app:" .. id, id) or group("win:" .. win.id, nil)
        g.wins[#g.wins + 1] = win
        if win == WM.active and win.state ~= "min" then g.active = true end
    end
    local clock = " " .. D.clock .. " "
    local trayW = 2 * #D.tray
    local PLAIN = { { "\131\131\131\131", "8888", "7777" }, { "\143\143\143\143", "7777", "____" } }
    for _, g in ipairs(groups) do
        local app = g.app and K.apps[g.app]
        local cell = isBig and 6 or 3
        if W - width - #clock - trayW < cell then break end
        local x1 = width + 1
        local mark = g.active and hexOf(theme.select) or (#g.wins > 0 and hexOf(colors.lightGray) or bar)
        if isBig then
            local icon = app and appIcon(app, false) or PLAIN
            add(6, function(r)
                if r == 1 then
                    -- several windows: a small count above the icon
                    local n = #g.wins > 1 and tostring(math.min(#g.wins, 9)) or " "
                    return "    " .. n .. " ", text:rep(6), bar:rep(6)
                end
                local part = icon[r - 1]
                local fill = r == 3 and mark or bar
                local f, b = iconColours(part[2], bar, fill), iconColours(part[3], bar, fill)
                return " " .. part[1] .. " ", text .. f .. text, bar .. b .. bar
            end)
        else
            -- one letter on the program's colour, a mark after it while it's open
            local tile = (app and app.icon and app.icon[1][3]:sub(1, 1)) or hexOf(colors.gray)
            if tile == "_" then tile = hexOf(theme.select) end
            tile = iconColours(tile, bar)
            local name = app and app.name or (g.wins[1] and g.wins[1].title) or "?"
            local fg = lightColours[2 ^ tonumber(tile, 16)] and "f" or "0"
            -- a dot while it's open, or how many windows when there's more than one
            local dot = #g.wins > 1 and tostring(math.min(#g.wins, 9)) or (#g.wins == 1 and "\7" or " ")
            plain(" " .. name:sub(1, 1):upper() .. dot, text .. fg .. (g.active and hexOf(theme.select) or text), bar .. tile .. bar)
        end
        barMap[#barMap + 1] = { x1 = x1, x2 = width, group = g }
    end
    local gap = math.max(0, W - width - #clock - trayW)
    plain((" "):rep(gap), text:rep(gap), bar:rep(gap))
    for _, item in ipairs(D.tray) do
        item.x = width + 2
        local colour = item.on and theme.taskbarText or colors.lightGray
        if item.id == "notes" then colour = sys.wm.unread > 0 and colors.orange or colors.lightGray end
        if item.id == "sound" and K.getSetting("sound.muted", false) then colour = colors.red end
        if item.id == "print" and item.stuck then colour = colors.orange end
        plain(" " .. item.char, text .. hexOf(colour), bar:rep(2))
    end
    D.clockX = width + 1
    plain(clock, text:rep(#clock), bar:rep(#clock))
    for r = 1, rowsN do
        local row = R[r]
        if #row[1] > W then row[1], row[2], row[3] = row[1]:sub(1, W), row[2]:sub(1, W), row[3]:sub(1, W) end
    end
    return R
end

------------------------------------------------------------------ start menu
local function closeMenu()
    sys.wm.popup = nil
    sys.wm.dirty = true
end

-- One column of menu items: a list of { text =, action = } / { sep = true } / { text =, group = }.
-- Returns the row text, colours for item i at width w, with sel highlighted.
local function menuRow(it, w, selected)
    local bg, fg = hexOf(theme.menu), hexOf(theme.menuText)
    if not it then return (" "):rep(w), fg:rep(w), bg:rep(w) end
    if it.sep then return ("\140"):rep(w), hexOf(colors.lightGray):rep(w), bg:rep(w) end
    -- The selected (or just tapped) item gets a light blue bar, like Windows.
    local text = "  " .. it.text
    if selected then fg, bg = hexOf(colors.black), hexOf(colors.lightBlue) end
    if it.group then text = text .. (" "):rep(w - #text - 2) .. "\16 " end
    if #text > w then text = text:sub(1, w) end -- never wider than the menu
    return text .. (" "):rep(w - #text), fg:rep(w), bg:rep(w)
end

-- Show which item was tapped for a moment, then do it (so a tap visibly lands).
local FLASH = 0.15
local function flashThen(fn)
    sys.wm.dirty = true
    sys.kernel.after(FLASH, fn)
end

-- A small menu at x, y in the Start menu's style (used for right-clicks on the desktop).
local function popupMenu(x, y, items)
    local WM = sys.wm
    local W, H = WM.size()
    local w = 4
    for _, it in ipairs(items) do w = math.max(w, #it.text + 4) end
    local h = #items
    x = math.max(1, math.min(x, W - w + 1))
    local D_ = sys.wm.desk()
    y = math.max(1, math.min(y, D_ - h + 1))
    WM.popup = {
        x = x, y = y, w = w, h = h, close = closeMenu,
        row = function(i) return menuRow(items[i], w, i == WM.popup.tapped) end,
        click = function(_, _, row)
            local it = items[row]
            if not it or it.sep or not it.action then closeMenu() return end
            WM.popup.tapped = row
            flashThen(function()
                closeMenu()
                it.action()
            end)
        end,
        key = function(k) if k ~= keys.leftCtrl then closeMenu() end end,
    }
    WM.dirty = true
end

-- Right-click menu for a program: open it, and pin it to (or unpin it from) the taskbar.
-- wins: its open windows, when it's from the taskbar (adds Close)
local function appMenu(x, y, id, wins)
    local K = sys.kernel
    local pinned = isPinned(id)
    local app = K.apps[id]
    local items = {
        { text = (wins and #wins > 0) and "New window" or "Open", action = function() K.launchApp(id) end },
        { text = pinned and "Unpin from taskbar" or "Pin to taskbar", action = function() setPinned(id, not pinned) end },
    }
    if app and app.icon then
        local shown = onDesktop(app)
        items[#items + 1] = { text = shown and "Remove from desktop" or "Add to desktop", action = function()
            setOnDesktop(id, not shown)
            D.refresh()
        end }
    end
    -- programs added with Add Program or Ember Store: change icon, uninstall (administrators only)
    -- a Shell inside the app's own private drive: for programs that say "now run X"
    if app and app.dir and app.dir:sub(1, 5) == "/opt/" and not app.store and K.apps.shell then
        items[#items + 1] = { text = "Open Shell here", action = function() K.openAppShell(id) end }
    end
    if app and app.dir and app.dir:sub(1, 5) == "/opt/" and K.session and K.session.admin then
        items[#items + 1] = { text = "Change icon", action = function() K.launchApp("iconpick", { id, n = 1 }) end }
        items[#items + 1] = { text = "Uninstall", action = function()
            sys.wm.notify({
                title = "Uninstall " .. app.name,
                text = "Remove " .. app.name .. " and its files in " .. app.dir .. "?",
                buttons = {
                    { "Uninstall", function()
                        if isPinned(id) then setPinned(id, false) end
                        fs.delete(app.dir)
                        K.scanApps()
                        D.refresh()
                    end },
                    { "Cancel", function() end },
                },
            })
        end }
    end
    -- windows out on a monitor (Extend): bring them back here
    local away = {}
    for _, win in ipairs(wins or {}) do if win.mon then away[#away + 1] = win end end
    if #away > 0 then
        items[#items + 1] = { text = "Move to this screen", action = function()
            for _, win in ipairs(away) do
                sys.wm.moveWindow(win, nil)
                sys.wm.focusWindow(win)
            end
        end }
    end
    if wins and #wins > 0 then
        items[#items + 1] = { text = #wins > 1 and "Close all windows" or "Close window", action = function()
            for _, win in ipairs(wins) do if win.proc then K.kill(win.proc) end end
        end }
    end
    popupMenu(x, y, items)
end


------------------------------------------------------------------ volume
-- Tapping the sound icon: a small panel with the system volume and mute.
local function volumePanel(item, iconX)
    local WM, K = sys.wm, sys.kernel
    local W = WM.size()
    local D_ = WM.desk()
    -- something playing in Phoenix Music: the panel grows to show it, with controls
    local media = K.media and K.procs[K.media.pid] and K.media
    local w, h = 26, media and 10 or 6 -- 4 rows for what's playing, under the Volume heading
    local x = math.max(1, math.min(iconX - w + 4, W - w + 1))
    local white, black, grey = hexOf(theme.menu), hexOf(theme.menuText), hexOf(colors.lightGray)
    local barX, barW = 4, w - 11 -- the slider, between the - and + buttons
    local function level() return math.max(0, math.min(100, tonumber(K.getSetting("sound.volume", 100)) or 100)) end
    local function set(v)
        v = math.max(0, math.min(100, math.floor(v / 5 + 0.5) * 5))
        K.setSetting("sound.volume", v)
        if v > 0 and K.getSetting("sound.muted", false) then K.setSetting("sound.muted", false) end
        WM.dirty = true
    end
    local function line(text, fg, bg)
        text = text .. (" "):rep(w - #text)
        return text:sub(1, w), (fg or black):rep(w), (bg or white):rep(w)
    end
    WM.popup = {
        x = x, y = D_ - h + 1, w = w, h = h, close = closeMenu,
        row = function(i)
            -- something playing: it goes under the Volume heading, above the slider
            local m = media and K.media
            if media and i >= 2 then
                if i <= 5 then
                    if not m then return line("") end
                    local function centred(text, fg)
                        text = text:sub(1, w - 2)
                        local left = math.floor((w - #text) / 2)
                        return line((" "):rep(left) .. text, fg)
                    end
                    if i == 2 then
                        -- a music note in a little box
                        local left = math.floor((w - 3) / 2)
                        return (" "):rep(left) .. " \14 " .. (" "):rep(w - left - 3),
                            black:rep(left) .. "000" .. black:rep(w - left - 3),
                            white:rep(left) .. hexOf(theme.start):rep(3) .. white:rep(w - left - 3)
                    elseif i == 3 then
                        return centred(m.title)
                    elseif i == 4 then
                        return centred(m.artist or "", grey)
                    end
                    return centred("\171      " .. (m.playing and "\149\149" or "\16 ") .. "      \187", hexOf(theme.start))
                end
                i = i - 4
            end
            local muted = K.getSetting("sound.muted", false)
            if i == 1 then
                local pct = muted and "Muted " or (level() .. "% ")
                local t = " Volume" .. (" "):rep(w - 7 - #pct) .. pct
                return t, ("0"):rep(w), hexOf(theme.select):rep(w)
            elseif i == 3 then
                local filled = math.floor(level() / 100 * barW + 0.5)
                local fill = muted and grey or hexOf(theme.start)
                local t = "  -" .. (" "):rep(barW) .. "+" .. (" "):rep(w - barW - 4)
                local f = black:rep(w)
                local b = white:rep(3) .. fill:rep(filled) .. hexOf(colors.gray):rep(barW - filled) .. white:rep(w - 3 - barW)
                return t, f, b
            elseif i == 5 then
                return line(" [" .. (muted and "x" or " ") .. "] Mute")
            elseif i == 6 then
                local where = #item.speakers > 0 and ("Speaker: " .. table.concat(item.speakers, ", ")) or "No speaker attached"
                return line(" " .. where, grey)
            end
            return line("")
        end,
        click = function(_, cx, cy)
            if media and cy >= 2 then
                if cy == 5 then
                    -- previous, play/pause, next: the left, middle and right of the row
                    K.mediaControl(cx <= math.floor(w / 3) and "prev" or (cx > w - math.floor(w / 3) and "next" or "toggle"))
                    WM.dirty = true
                    return
                end
                if cy < 5 then return end
                cy = cy - 4
            end
            if cy == 3 then
                if cx <= barX - 1 then set(level() - 10)
                elseif cx >= barX + barW then set(level() + 10)
                else set((cx - barX) / math.max(1, barW - 1) * 100) end
            elseif cy == 5 then
                K.setSetting("sound.muted", not K.getSetting("sound.muted", false))
            end
            WM.dirty = true
        end,
        key = function(k)
            if k == keys.left or k == keys.down then set(level() - 5)
            elseif k == keys.right or k == keys.up then set(level() + 5)
            elseif k ~= keys.leftCtrl then closeMenu() end
        end,
    }
    WM.dirty = true
end

-- Settings pages the Start menu's search can find (Security only shows for admins)
local SETTINGS_PAGES = { "Personalise", "Users", "Updates", "Display", "Devices", "Storage", "Sharing", "Security", "About" }

local function openMenu()
    local K = sys.kernel
    local H = sys.wm.desk() -- the menu sits on top of the taskbar
    local MENU_W = menuWidth()
    local FLY_W = big() and 20 or 16
    -- Apps with a group (e.g. "Utilities") go in a sub-menu that pops out to the side.
    local all, groups, items = {}, {}, {}
    for _, app in ipairs(K.appOrder) do
        if not app.hidden then
            local entry = { text = app.name, id = app.id, action = function() K.launchApp(app.id) end }
            all[#all + 1] = entry
            if type(app.group) == "string" then
                local g = groups[app.group]
                if not g then
                    g = { text = app.group, group = app.group, items = {} }
                    groups[app.group] = g
                    items[#items + 1] = g
                end
                g.items[#g.items + 1] = entry
            else
                items[#items + 1] = entry
            end
        end
    end
    -- Plain apps first, then the groups, each keeping their order.
    local plain, grouped = {}, {}
    for _, it in ipairs(items) do
        if it.group then grouped[#grouped + 1] = it else plain[#plain + 1] = it end
    end
    items = plain
    for _, g in ipairs(grouped) do items[#items + 1] = g end
    items[#items + 1] = { sep = true }
    items[#items + 1] = { text = "Lock", action = function() K.power("lock") end }
    items[#items + 1] = { text = "Sign out", action = function() K.power("logoff") end }
    items[#items + 1] = { text = "Restart", action = function() K.power("reboot") end }
    items[#items + 1] = { text = "Shut down", action = function() K.power("shutdown") end }
    local menuItems = items
    -- Type to search: apps (in groups too) and Settings pages, best matches first
    local query = ""
    local function search(q)
        q = q:lower()
        local starts, has = {}, {}
        local function consider(it)
            local name = it.text:lower()
            if name:sub(1, #q) == q then starts[#starts + 1] = it
            elseif name:find(q, 1, true) then has[#has + 1] = it end
        end
        for _, it in ipairs(all) do consider(it) end
        if K.apps.settings then
            for _, page in ipairs(SETTINGS_PAGES) do
                if page ~= "Security" or (K.session and K.session.admin) then
                    local it = { text = "Settings: " .. page, action = function() K.launchApp("settings", { page:lower(), n = 1 }) end }
                    local name = page:lower()
                    if name:sub(1, #q) == q then starts[#starts + 1] = it
                    elseif name:find(q, 1, true) or ("settings"):sub(1, #q) == q then has[#has + 1] = it end
                end
            end
        end
        for _, it in ipairs(has) do starts[#starts + 1] = it end
        if #starts == 0 then starts[1] = { text = "No matches", dim = true } end
        return starts
    end

    -- The menu is as tall as it needs, up to the whole screen above the taskbar; past
    -- that, it scrolls (wheel or arrows), with \30 / \31 showing there's more.
    local fullH = math.min(#menuItems + 2, H)
    local h = fullH
    local menuY = H - h + 1
    local sel, top = 0, 0
    local menu
    local function visible() return h - 2 end
    local function keepInView()
        if sel < 1 then return end
        if sel <= top then top = sel - 1 end
        if sel > top + visible() then top = sel - visible() end
    end

    local function closeFlyout()
        menu.flyout = nil
        sys.wm.dirty = true
    end

    local function openFlyout(i)
        local g = items[i]
        local fsel, ftop = 0, 0
        local fh = math.min(#g.items, H)
        local fw = FLY_W -- wide enough for the longest name in it
        for _, it in ipairs(g.items) do fw = math.max(fw, #it.text + 3) end
        local fly = { x = MENU_W + 1, w = fw, h = fh, group = i }
        fly.y = math.max(1, math.min(menuY + (i - top) + 1, H - fh + 1)) -- line up with the group's row, but stay above the taskbar
        local function run(j)
            local it = g.items[j]
            if it then
                fsel = j
                flashThen(function()
                    closeMenu()
                    it.action()
                end)
            end
        end
        local function inView()
            if fsel <= ftop then ftop = fsel - 1 end
            if fsel > ftop + fh then ftop = fsel - fh end
            ftop = math.max(0, math.min(ftop, #g.items - fh))
        end
        fly.row = function(j)
            local idx = j + ftop
            local text, fg, bg = menuRow(g.items[idx], fw, idx == fsel)
            -- more above / below: a little arrow at the right of the end rows
            if (j == 1 and ftop > 0) or (j == fh and ftop + fh < #g.items) then
                text = text:sub(1, fw - 1) .. (j == 1 and "\30" or "\31")
            end
            return text, fg, bg
        end
        fly.scroll = function(dir)
            ftop = math.max(0, math.min(ftop + dir, #g.items - fh))
        end
        fly.click = function(button, x, y)
            local it = g.items[y + ftop]
            if button == 2 and it and it.id then
                appMenu(fly.x + x - 1, fly.y + y - 1, it.id)
                return
            end
            run(y + ftop)
        end
        fly.key = function(k)
            if k == keys.down then fsel = fsel % #g.items + 1 inView()
            elseif k == keys.up then fsel = (fsel - 2) % #g.items + 1 inView()
            elseif k == keys.enter or k == keys.right then run(fsel)
            elseif k == keys.left then closeFlyout()
            end
        end
        menu.flyout = fly
        sys.wm.dirty = true
    end

    local function choose(i)
        local it = items[i]
        if not it or it.dim then return end
        if it.group then
            sel = i
            if menu.flyout and menu.flyout.group == i then closeFlyout() else openFlyout(i) end
        elseif it.action then
            sel = i
            flashThen(function()
                closeMenu()
                it.action()
            end)
        end
    end

    local function setQuery(q)
        query = q
        if menu.flyout then closeFlyout() end
        if query == "" then
            items = menuItems
            sel = 0
        else
            items = search(query)
            sel = 1
        end
        top = 0
        -- the menu keeps its full height while searching, so it doesn't jump about
        menu.h, menu.y = h, menuY
        sys.wm.dirty = true
    end

    menu = {
        start = true,
        x = 1, y = menuY, w = MENU_W, h = h, close = closeMenu,
        row = function(i)
            if i == 1 then
                local name = " \2 " .. K.session.name
                if K.session.admin then name = name .. " (admin)" end
                name = name:sub(1, MENU_W)
                return name .. (" "):rep(MENU_W - #name), ("0"):rep(MENU_W), hexOf(theme.select):rep(MENU_W)
            end
            if i == 2 then
                -- the search box: just start typing
                local bg, grey = hexOf(colors.lightGray), hexOf(colors.gray)
                local shown = query == "" and " Type to search" or (" " .. query .. "_")
                if #shown > MENU_W - 1 then shown = " " .. shown:sub(#shown - MENU_W + 3) end
                shown = shown .. (" "):rep(MENU_W - #shown)
                local fg = query == "" and grey or hexOf(colors.black)
                return shown, fg:rep(MENU_W), bg:rep(MENU_W)
            end
            local idx = i - 2 + top
            local it = items[idx]
            local text, fg, bg = menuRow(it, MENU_W, idx == sel)
            if it and it.dim then fg = hexOf(colors.gray):rep(MENU_W) end
            if (i == 3 and top > 0) or (i == h and top + visible() < #items) then
                text = text:sub(1, MENU_W - 1) .. (i == 3 and "\30" or "\31")
            end
            return text, fg, bg
        end,
        scroll = function(dir)
            top = math.max(0, math.min(top + dir, #items - visible()))
        end,
        char = function(c)
            if #query < 30 then setQuery(query .. c) end
        end,
        click = function(button, x, y)
            if y <= 2 then return end
            local it = items[y - 2 + top]
            if button == 2 and it and it.id then
                appMenu(x, menuY + y - 1, it.id)
                return
            end
            if menu.flyout and it ~= items[menu.flyout.group] then closeFlyout() end
            choose(y - 2 + top)
        end,
        key = function(k)
            if menu.flyout then return menu.flyout.key(k) end
            if k == keys.backspace then
                if query ~= "" then setQuery(query:sub(1, -2)) end
                return
            end
            local step = (k == keys.down and 1) or (k == keys.up and -1) or 0
            if step ~= 0 then
                local n = 0
                repeat
                    sel = sel + step
                    if sel < 1 then sel = #items elseif sel > #items then sel = 1 end
                    n = n + 1
                until not items[sel].sep or n > #items
                keepInView()
            elseif k == keys.enter or (k == keys.right and items[sel] and items[sel].group) then
                choose(sel)
            end
        end,
    }
    sys.wm.popup = menu
    sys.wm.dirty = true
end

function D.taskbarClick(button, x)
    local WM = sys.wm
    local K = sys.kernel
    if x <= #(big() and START_BIG or START) then
        if WM.popup then closeMenu() else openMenu() end
        return
    end
    for _, m in ipairs(barMap) do
        if x >= m.x1 and x <= m.x2 then
            local g = m.group
            if button == 2 then
                -- above the taskbar, like Windows
                if g.app then
                    appMenu(m.x1, select(1, WM.desk()), g.app, g.wins)
                elseif g.wins[1] then
                    local win = g.wins[1]
                    popupMenu(m.x1, select(1, WM.desk()), { { text = "Close window", action = function() K.kill(win.proc) end } })
                end
            elseif #g.wins == 0 then
                K.launchApp(g.app)
            elseif #g.wins == 1 then
                local win = g.wins[1]
                if win == WM.active and win.state ~= "min" then WM.minimise(win) else WM.focusWindow(win) end
            else
                -- several windows of one program: pick which
                local items = {}
                for _, win in ipairs(g.wins) do
                    items[#items + 1] = { text = win.title, action = function() WM.focusWindow(win) end }
                end
                if g.app then items[#items + 1] = { text = "New window", action = function() K.launchApp(g.app) end } end
                popupMenu(m.x1, select(1, WM.desk()) - #items + 1, items)
            end
            return
        end
    end
    for _, item in ipairs(D.tray) do
        if item.x and (x == item.x or x == item.x - 1) then
            if item.id == "sound" then volumePanel(item, item.x)
            elseif item.id == "notes" then notifications()
            elseif item.id == "print" then sys.kernel.launchApp("printq")
            else trayDetails(item) end
            return
        end
    end
    if D.clockX and x >= D.clockX then clockDetails() end
end

------------------------------------------------------------------ desktop icons
local function openIcon(icon)
    local K = sys.kernel
    if icon.app then
        K.launchApp(icon.app)
    elseif icon.shortcut or icon.file then
        local ok, err = K.openFile(icon.shortcut or icon.file)
        if not ok then sys.wm.alert(icon.file and "Desktop" or "Shortcut", tostring(err)) end
    end
end

-- Something landed in or left the Desktop folder: show it straight away.
function D.checkFolder()
    local s = sys.kernel.session
    if not s then return end
    local folder = "/usr/" .. s.name .. "/desktop"
    local ok, names = pcall(fs.list, folder)
    if not ok then names = {} end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    local now = folder .. "|" .. table.concat(names, "|")
    if now ~= D.folderSeen then D.refresh() end
end

------------------------------------------------------------------ dragging icons
-- Press on an icon and drag: it follows the pointer from spot to spot on the grid,
-- and stays where it's let go (swapping with any icon already there). Saved per user.
local pressed -- { entry, x, y } from the last click on an icon

local function spotAt(x, y)
    local g = D.grid
    if not g then return nil end
    local col = math.floor((x - 2 + g.sx / 2 - g.lw / 2) / g.sx + 0.5)
    local line = math.floor((y - 2) / g.sy)
    col = math.max(0, math.min(g.cols - 1, col))
    line = math.max(0, math.min(g.lines - 1, line))
    return col, line
end

function D.drag(x, y)
    if not pressed then return end
    if not D.dragging then
        if math.abs(x - pressed.x) + math.abs(y - pressed.y) < 2 then return end -- a wobble, not a drag
        D.dragging = { key = pressed.entry.key, from = pressed.entry.col .. "," .. pressed.entry.line, snapshot = {} }
        -- everything else stays put while this one moves
        for _, icon in ipairs(D.icons) do D.dragging.snapshot[icon.key] = icon.col .. "," .. icon.line end
    end
    local col, line = spotAt(x, y)
    if col and (col ~= D.dragging.col or line ~= D.dragging.line) then
        D.dragging.col, D.dragging.line = col, line
        D.selected = pressed.entry.key
        build()
        sys.wm.dirty = true
        sys.wm.invalidate()
    end
end

function D.release(x, y)
    local d = D.dragging
    local entry = pressed and pressed.entry
    pressed, D.dragging = nil, nil
    -- a file or folder from the desktop let go over a Files window: it goes in there
    if d and entry and (entry.file or entry.shortcut) and x and y then
        local win, lx, ly = sys.wm.contentAt(x, y)
        local q = win and win.proc
        local K = sys.kernel
        if q and q.app == "files" and q.status == "alive" and K.session and q.user == K.session.name then
            local data = textutils.serialize({ entry.file or entry.shortcut })
            K.after(0, function() K.resume(q, "phoenix_drop", data, lx, ly) end)
            sys.wm.focusWindow(win)
            build()
            sys.wm.dirty = true
            return
        end
    end
    if not d or not d.col then return end
    local K = sys.kernel
    -- save where everything is now, so nothing else shuffles round it
    local layout = {}
    for _, icon in ipairs(D.icons) do layout[icon.key] = icon.col .. "," .. icon.line end
    layout[d.key] = d.col .. "," .. d.line
    K.setSetting("desktop.layout", layout)
    lastIconClick = nil
end

function D.click(button, x, y)
    local hit
    for _, icon in ipairs(D.icons) do
        if x >= icon.x and x < icon.x + icon.w and y >= icon.y and y < icon.y + icon.h then hit = icon end
    end
    if button == 2 then
        D.selected = hit and hit.key or nil
        build()
        local K = sys.kernel
        if hit and hit.shortcut then
            popupMenu(x, y, {
                { text = "Open", action = function() openIcon(hit) end },
                { text = "Remove shortcut", action = function()
                    fs.delete(hit.shortcut)
                    D.selected = nil
                    D.refresh()
                end },
            })
        elseif hit and hit.file then
            popupMenu(x, y, {
                { text = "Open", action = function() openIcon(hit) end },
                { text = "Show in Files", action = function() K.launchApp("files", { "/usr/" .. K.session.name .. "/desktop", n = 1 }) end },
            })
        elseif hit and hit.app and not K.apps[hit.app].hidden then
            appMenu(x, y, hit.app)
        elseif hit then
            popupMenu(x, y, { { text = "Open", action = function() openIcon(hit) end } })
        else
            popupMenu(x, y, {
                { text = "Open Files", action = function() K.launchApp("files") end },
                { text = "Personalise", action = function() K.launchApp("settings") end },
                { text = "Refresh", action = function() D.refresh() end },
            })
        end
        return
    end
    pressed = hit and { entry = hit, x = x, y = y } or nil
    local now = os.epoch("utc")
    if hit and lastIconClick and lastIconClick.key == hit.key and now - lastIconClick.at < 500 then
        lastIconClick = nil
        D.selected = nil
        build()
        openIcon(hit)
        return
    end
    lastIconClick = hit and { key = hit.key, at = now } or nil
    D.selected = hit and hit.key or nil
    D.refresh()
end

------------------------------------------------------------------ session
function D.start()
    generation = generation + 1
    local mine = generation
    D.selected = nil
    D.clock = clockText()
    scanTray()
    sys.wm.resize() -- picks up this user's big-screen setting, and rebuilds the desktop
    build()
    local function tick()
        if generation ~= mine then return end
        local now = clockText()
        if now ~= D.clock then
            D.clock = now
            sys.wm.dirty = true
        end
        sys.kernel.after(1, tick)
    end
    sys.kernel.after(1, tick)
end

function D.stop()
    generation = generation + 1
    closeMenu()
end

return D
