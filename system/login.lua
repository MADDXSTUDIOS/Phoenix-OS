-- Phoenix OS sign-in, lock and first-run setup screens.
--
-- Sign-in comes in two styles, picked in Settings > Users (stored in /etc/login.cfg):
--   profiles  every account as a tile; tap yours and type your password (default)
--   text      type a username and password, for computers where the list of
--             accounts shouldn't be on show
-- All of them sit on the Phoenix OS background with the logo at the bottom.
local sys = sys
local ui, theme = sys.ui, sys.theme
local L = {}

local CONFIG = "/etc/login.cfg"
local BG = colors.blue -- the background's main colour, for text sitting on it

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

function L.style()
    local f = fs.open(CONFIG, "r")
    local cfg = f and textutils.unserialize(f.readAll() or "") or {}
    if f then f.close() end
    return cfg.style == "text" and "text" or "profiles"
end

------------------------------------------------------------------ avatars
-- A person on a coloured square; each account gets its own colour from its name.
local AVATAR_COLOURS = { "1", "e", "a", "d", "9", "2", "c", "5" }
local function avatarColour(name)
    local n = 0
    for i = 1, #name do n = (n * 31 + name:byte(i)) % 997 end
    return AVATAR_COLOURS[n % #AVATAR_COLOURS + 1]
end
-- 12x9 pixel art: X is the account's colour, 0 the person
local AVATAR = {
    { "\128\128\135\139\128\128", "XXXXXX", "XX00XX" },
    { "\128\159\132\136\144\128", "XXXX0X", "X000XX" },
    { "\143\143\143\143\143\143", "X0000X", "______" },
}
local AVATAR_W = 6

local function drawAvatar(t, x, y, name, under)
    local c = name == "guest" and "8" or avatarColour(name) -- guest is always grey
    for i, part in ipairs(AVATAR) do
        t.setCursorPos(x, y + i - 1)
        t.blit(part[1], part[2]:gsub("X", c):gsub("_", under), part[3]:gsub("X", c):gsub("_", under))
    end
end

------------------------------------------------------------------ the screen
-- Show a full-screen system screen. build(form, W, H) adds the widgets.
local function show(build)
    local WM = sys.wm
    local W, H = WM.size()
    local ov, form
    ov = WM.newOverlay(function(name, a, b, c)
        if name == "terminate" then return end
        form:event(name, a, b, c)
        if WM.overlay == ov then form:draw() end
    end)
    form = ui.form(ov.term, { bg = BG, fg = colors.white })
    build(form, W, H)
    ov.resize = function() show(build) end
    WM.overlay = ov
    form:draw()
    WM.invalidate()
    return form
end

-- The background picture, the computer's name in the corner and the power and
-- keyboard buttons along the bottom. extra(t) draws anything else on top.
local function backdrop(form, W, H, extra)
    local rows = sys.wallpaper.render("signin", W, H)
    form.paint = function(t)
        for y = 1, H do
            t.setCursorPos(1, y)
            t.blit(rows[y][1], rows[y][2], rows[y][3])
        end
        local host = sys.kernel.hostname()
        t.setBackgroundColour(BG)
        t.setTextColour(theme.desktopText)
        t.setCursorPos(W - #host, 1)
        t.write(host)
        local ver = "Phoenix OS " .. sys.edition .. " " .. sys.version
        t.setTextColour(colors.lightGray)
        t.setCursorPos(W - #ver, 2)
        t.write(ver)
        if extra then extra(t) end
    end
    form:add(ui.button({ x = W - 9, y = H, text = "Restart", bg = colors.gray, fg = colors.white,
        onClick = function() sys.kernel.power("reboot") end }))
    form:add(ui.button({ x = W - 21, y = H, text = "Shut down", bg = colors.gray, fg = colors.white,
        onClick = function() sys.kernel.power("shutdown") end }))
end

-- The top row for a block of `rows` rows, centred in the clear space between the
-- top of the screen and the swooshes above the logo (matches pictures.signin).
local function centredTop(H, rows)
    local ph = H * 3
    local mini = ph < 90
    local topPx = math.floor((ph - (mini and 6 or 16) - (mini and 5 or 8)) / 3) * 3
    local clearTo = math.floor((topPx - ph * 0.12) / 3) -- last row above the swooshes
    return math.max(2, math.floor((2 + clearTo - rows) / 2) + 1)
end

-- A password box with a go button beside it, centred at row y. Returns the input and a message label.
local function passwordRow(form, W, y, onGo)
    local w = math.min(24, W - 8)
    local x = math.floor((W - w - 4) / 2) + 1
    local pass = form:add(ui.input({ x = x, y = y, w = w, mask = "\7", maxLen = 32, placeholder = "Password" }))
    local go = form:add(ui.button({ x = x + w + 1, y = y, text = "\16", bg = theme.start, fg = colors.white, onClick = onGo }))
    local msg = form:add(ui.label({ x = 2, y = y + 1, w = W - 2, text = "", align = "centre", fg = colors.yellow, bg = BG }))
    pass.onEnter = onGo
    return pass, msg, go
end

-- A white panel for the text-style screens; returns its x, y.
local function panel(W, H, pw, ph)
    return math.floor((W - pw) / 2) + 1, math.max(2, math.floor((H - ph) / 2) - 1)
end

local function panelPaint(px, py, pw, ph, title)
    return function(t)
        t.setBackgroundColour(colors.white)
        for y = py, py + ph - 1 do
            t.setCursorPos(px, y)
            t.write((" "):rep(pw))
        end
        t.setCursorPos(px, py)
        t.setBackgroundColour(theme.titleActive)
        t.setTextColour(colors.white)
        t.write((" " .. title .. (" "):rep(pw)):sub(1, pw))
    end
end

local function field(form, px, y, label, w, mask)
    form:add(ui.label({ x = px + 2, y = y, text = label, fg = colors.black, bg = colors.white }))
    return form:add(ui.input({ x = px + 13, y = y, w = w, mask = mask, maxLen = 32 }))
end

------------------------------------------------------------------ first run
function L.setup()
    show(function(form, W, H)
        local pw, ph = 37, 13
        local px, py = panel(W, H, pw, ph)
        backdrop(form, W, H, panelPaint(px, py, pw, ph, "Welcome to Phoenix OS"))
        form:add(ui.label({ x = px + 2, y = py + 2, text = "Create the administrator account:", fg = colors.gray, bg = colors.white }))
        local user = field(form, px, py + 4, "Username", 21)
        local pass = field(form, px, py + 6, "Password", 21, "\7")
        local again = field(form, px, py + 8, "Confirm", 21, "\7")
        local msg = form:add(ui.label({ x = px + 2, y = py + 9, w = pw - 4, text = "", fg = colors.red, bg = colors.white }))
        -- easier to see and tap: the big taskbar and icons (Settings > Personalise > Big screen)
        local bigger = form:add(ui.checkbox({ x = px + 2, y = py + 10, text = "Bigger taskbar and icons", bg = colors.white }))
        local function create()
            local name = trim(user.value):lower()
            local ok, err = sys.users.validName(name)
            if not ok then msg.text = err form:setFocus(user) return end
            if pass.value ~= again.value then
                msg.text = "The passwords don't match"
                again:set("")
                form:setFocus(again)
                return
            end
            ok, err = sys.users.add(name, pass.value, true)
            if not ok then msg.text = err return end
            sys.kernel.log("INFO", "Setup finished: administrator " .. name .. " created")
            sys.kernel.startSession(sys.users.get(name))
            if bigger.value then sys.kernel.setSetting("display.big", "on") end
        end
        user.onEnter = function() form:setFocus(pass) end
        pass.onEnter = function() form:setFocus(again) end
        again.onEnter = create
        form:add(ui.button({ x = px + pw - 18, y = py + 11, w = 16, text = "Create account", bg = colors.blue, fg = colors.white, onClick = create }))
        form:setFocus(user)
    end)
end

------------------------------------------------------------------ new password
-- After an administrator reset someone's password: they choose a new one (or none).
function L.newPassword(account)
    show(function(form, W, H)
        local pw, ph = 37, 12
        local px, py = panel(W, H, pw, ph)
        backdrop(form, W, H, panelPaint(px, py, pw, ph, "Choose a new password"))
        form:add(ui.label({ x = px + 2, y = py + 2, w = pw - 4, text = "That was a temporary password.", fg = colors.gray, bg = colors.white }))
        form:add(ui.label({ x = px + 2, y = py + 3, w = pw - 4, text = "Choose your own (blank for none).", fg = colors.gray, bg = colors.white }))
        local pass = field(form, px, py + 5, "Password", 21, "\7")
        local again = field(form, px, py + 7, "Confirm", 21, "\7")
        local msg = form:add(ui.label({ x = px + 2, y = py + 8, w = pw - 4, text = "", fg = colors.red, bg = colors.white }))
        local function go()
            if pass.value ~= again.value then
                msg.text = "The passwords don't match"
                again:set("")
                form:setFocus(again)
                return
            end
            local ok, err = sys.users.setPassword(account.name, pass.value)
            if not ok then msg.text = err return end
            sys.kernel.log("INFO", account.name .. " chose a new password after a reset")
            sys.kernel.startSession(sys.users.get(account.name))
        end
        pass.onEnter = function() form:setFocus(again) end
        again.onEnter = go
        form:add(ui.button({ x = px + pw - 13, y = py + 10, w = 11, text = "Continue", bg = colors.blue, fg = colors.white, onClick = go }))
        form:setFocus(pass)
    end)
end

-- The accounts file is damaged (and its backup): don't treat it as a new computer.
function L.damaged()
    show(function(form, W, H)
        local pw, ph = 42, 12
        local px, py = panel(W, H, pw, ph)
        backdrop(form, W, H, panelPaint(px, py, pw, ph, "Accounts can't be read"))
        local lines = {
            "The accounts file (/etc/users.db) is",
            "damaged, and so is its backup.",
            "",
            "Restart and press F8 for recovery.",
            "From there you can wipe the computer,",
            "or put back a copy of users.db.",
        }
        for i, l in ipairs(lines) do
            form:add(ui.label({ x = px + 2, y = py + 1 + i, w = pw - 4, text = l, fg = colors.gray, bg = colors.white }))
        end
        form:add(ui.button({ x = px + pw - 12, y = py + 10, w = 10, text = "Restart", bg = colors.blue, fg = colors.white,
            onClick = function() os.reboot() end }))
    end)
end

-- Signed in: straight to the desktop, or to choosing a new password after a reset.
local function signedIn(account)
    if account.mustChange then return L.newPassword(account) end
    sys.kernel.startSession(account)
end

------------------------------------------------------------------ sign in: profiles
-- What to say after a wrong password: the usual, or how long the lockout is.
local function wrong(name, text)
    local wait = sys.users.lockedFor(name)
    if wait then return "Too many tries. Wait " .. wait .. "s and try again" end
    return text
end

local function failed(name, pass, msg, form, text)
    sys.kernel.log("WARN", "Failed sign-in for '" .. name:sub(1, 16) .. "'")
    msg.text = wrong(name, text)
    pass:set("")
    form:setFocus(pass)
end

local function showProfiles()
    local users = sys.users.list()
    table.sort(users, function(a, b) return a.name < b.name end)
    if sys.kernel.guestEnabled() then users[#users + 1] = { name = "guest", guest = true } end
    local chosen -- nobody until a tile is tapped: then the password box appears under it
    show(function(form, W, H)
        local tileW = 13
        local perRow = math.max(1, math.min(#users, math.floor((W - 2) / tileW)))
        local rowsOfTiles = math.ceil(#users / perRow)
        local tilesTop = centredTop(H, rowsOfTiles * 5 + 2) -- tiles, then the password and message
        local pass, msg, go

        -- The tiles: avatar and name; the chosen one is highlighted.
        local tiles = { x = 1, y = tilesTop, spots = {} }
        function tiles:hit(x, y)
            for _, s in ipairs(self.spots) do
                if x >= s.x and x < s.x + tileW and y >= s.y and y < s.y + 5 then return true end
            end
            return false
        end
        function tiles:draw(t)
            self.spots = {}
            for i, u in ipairs(users) do
                local row, col = math.floor((i - 1) / perRow), (i - 1) % perRow
                local inRow = math.min(perRow, #users - row * perRow)
                local left = math.floor((W - inRow * tileW) / 2) + 1
                local x, y = left + col * tileW, self.y + row * 5
                local on = u.name == chosen
                drawAvatar(t, x + math.floor((tileW - AVATAR_W) / 2), y, u.name, on and "0" or "b")
                local name = (u.guest and "Guest" or u.name):sub(1, tileW - 1)
                t.setCursorPos(x, y + 3)
                t.setBackgroundColour(on and colors.white or BG)
                t.setTextColour(on and colors.black or colors.white)
                local pad = math.floor((tileW - #name) / 2)
                t.write((" "):rep(pad) .. name .. (" "):rep(tileW - #name - pad))
                self.spots[#self.spots + 1] = { x = x, y = y, name = u.name }
            end
        end
        function tiles:click(_, x, y)
            for _, s in ipairs(self.spots) do
                if x >= s.x and x < s.x + tileW and y >= s.y and y < s.y + 5 then
                    -- the guest tile signs straight in: no password
                    if s.name == "guest" and sys.kernel.startGuest() then return end
                    -- no password on this account: a tap signs in
                    local account = sys.users.get(s.name)
                    if account and account.noPassword then return signedIn(account) end
                    chosen = s.name
                    msg.text = ""
                    pass:set("")
                    pass.hidden, go.hidden = false, false
                    form:setFocus(pass)
                end
            end
        end
        backdrop(form, W, H)
        form:add(tiles)
        local passY = tilesTop + rowsOfTiles * 5
        local function signIn()
            if not chosen then return end
            local account = sys.users.verify(chosen, pass.value)
            if account then signedIn(account) else failed(chosen, pass, msg, form, "That password isn't right") end
        end
        pass, msg, go = passwordRow(form, W, passY, signIn)
        pass.hidden, go.hidden = true, true
        msg.text = "Tap your account to sign in"
        form:setFocus(tiles)
    end)
end

------------------------------------------------------------------ sign in: text
local function showText()
    show(function(form, W, H)
        local pw, ph = 33, 8
        local px, py = panel(W, H, pw, ph)
        backdrop(form, W, H, panelPaint(px, py, pw, ph, "Sign in"))
        local user = field(form, px, py + 2, "Username", 17)
        local pass = field(form, px, py + 4, "Password", 17, "\7")
        local msg = form:add(ui.label({ x = px + 2, y = py + 5, w = pw - 4, text = "", fg = colors.red, bg = colors.white }))
        local function signIn()
            local name = trim(user.value):lower()
            if name == "guest" and pass.value == "" and sys.kernel.startGuest() then return end
            local account = sys.users.verify(name, pass.value)
            if account then signedIn(account) else failed(name, pass, msg, form, "Wrong username or password") end
        end
        user.onEnter = function() form:setFocus(pass) end
        pass.onEnter = signIn
        form:add(ui.button({ x = px + pw - 13, y = py + 6, w = 11, text = "Sign in", bg = colors.blue, fg = colors.white, onClick = signIn }))
        form:setFocus(user)
    end)
end

function L.show()
    if sys.users.damaged() then return L.damaged() end
    if sys.users.count() == 0 then return L.setup() end
    sys.kernel.wipeGuest() -- anything a guest left behind (say, the power went mid-session)
    if L.style() == "text" then return showText() end
    return showProfiles()
end

------------------------------------------------------------------ lock
-- Programs keep running behind the lock screen; only the keyboard and mouse are held.
-- It shows the signed-in account's tile, whichever sign-in style is in use.
function L.lock()
    local K = sys.kernel
    local name = K.session.name
    K.log("INFO", name .. " locked the computer")
    show(function(form, W, H)
        local top = centredTop(H, 8) -- tile, name, password, sign out
        backdrop(form, W, H, function(t)
            drawAvatar(t, math.floor((W - AVATAR_W) / 2) + 1, top, name, "b")
            local text = (name == "guest" and "Guest" or name) .. "  \7  Locked"
            t.setCursorPos(math.floor((W - #text) / 2) + 1, top + 3)
            t.setBackgroundColour(BG)
            t.setTextColour(colors.white)
            t.write(text)
        end)
        local me = not K.session.guest and sys.users.get(name)
        if K.session.guest or (me and me.noPassword) then -- no password to ask for
            local unlockBtn = form:add(ui.button({ x = math.floor((W - 10) / 2) + 1, y = top + 5, text = " Unlock ", bg = theme.start, fg = colors.white,
                onClick = function() sys.wm.overlay = nil sys.wm.invalidate() end }))
            form:add(ui.button({ x = math.floor((W - 10) / 2) + 1, y = top + 7, text = "Sign out", bg = colors.gray, fg = colors.white,
                onClick = function() K.power("logoff") end }))
            form:setFocus(unlockBtn) -- Enter unlocks, not the Restart button
            return
        end
        local pass, msg
        local function unlock()
            if sys.users.verify(name, pass.value) then
                sys.wm.overlay = nil
                sys.wm.invalidate()
            else
                K.log("WARN", "Failed unlock for " .. name)
                msg.text = wrong(name, "That password isn't right")
                pass:set("")
            end
        end
        pass, msg = passwordRow(form, W, top + 5, unlock)
        form:add(ui.button({ x = math.floor((W - 10) / 2) + 1, y = top + 7, text = "Sign out", bg = colors.gray, fg = colors.white,
            onClick = function() K.power("logoff") end }))
        form:setFocus(pass)
    end)
end

return L
