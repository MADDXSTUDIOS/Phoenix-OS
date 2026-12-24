-- Phoenix OS window manager: windows, their title bars and borders, mouse and
-- keyboard routing, and the compositor that builds each frame.
--
-- Every program draws into its own off-screen buffer. The compositor layers the
-- desktop, the windows (bottom to top), any pop-up menu and the taskbar into
-- rows of text, and only sends the rows that changed to the real screen.
--
-- Monitors (set up in Settings > Display, saved in /etc/display.cfg) can:
--   mirror   show the main screen, scaled to fit; taps work like clicks
--   extend   be a second desktop: windows go there with their title bar's arrow
--            button, or by dragging them off the side of the screen it's set on
-- Monitors only send taps, so there's no dragging or right-clicking on them.
local sys = sys
local native, theme = sys.native, sys.theme
local WM = { stack = {}, active = nil, dirty = true, overlay = nil, popup = nil, mons = {} }
local W, H
local B, D = 1, 1 -- taskbar height, and the last row above it
local prev = {}
local nextId = 1
local drag -- { win, mode = "move" | "resize", ox, oy, rw, rh }
local mouseTarget -- window receiving the rest of a click-drag-release
local lastTitleClick

local hexOf = {}
for i = 0, 15 do hexOf[2 ^ i] = ("%x"):format(i) end
WM.hexOf = hexOf

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

------------------------------------------------------------------ geometry
-- Screen size and big screen mode. On anything roomier than a standard advanced
-- computer (51x19) Phoenix uses a taller taskbar and medium icons; the setting
-- "display.big" (auto / on / off) can force it either way.
local function layout()
    W, H = native.getSize()
    local mode = "auto"
    if sys.kernel and sys.kernel.session then mode = sys.kernel.getSetting("display.big", "auto") end
    local big
    if mode == "on" then big = true
    elseif mode == "off" then big = false
    else big = W >= 80 and H >= 30 end
    if H < 12 then big = false end
    WM.big = big
    B = big and 3 or 1
    D = H - B
end

local function isMax(win) return win.state == "max" end

-- Full screen (games): the window takes the taskbar's rows too, keeping its title bar.
-- Returns the full-screen window while it's showing on the main screen.
local function fullOn()
    local f = WM.full
    return f and f.state ~= "min" and not f.mon and f or nil
end

-- The area a window lives in: the main screen above the taskbar, or a monitor.
local function area(win)
    local m = win.mon
    if m then return m.w, m.h end
    if win == WM.full then return W, H end
    return W, D
end

-- Where the program's own area sits on its screen: x, y, width, height.
local function content(win)
    local aw, ah = area(win)
    if win.bare then return win.x, win.y, win.w, win.h end
    if isMax(win) then return 1, 2, aw, ah - 1 end
    return win.x + 1, win.y + 1, win.w - 2, win.h - 2
end

local function outer(win)
    local aw, ah = area(win)
    if isMax(win) then return 1, 1, aw, ah end
    return win.x, win.y, win.w, win.h
end

local function fitBuffer(win, notify)
    local _, _, cw, ch = content(win)
    local ow, oh = win.buf.getSize()
    if ow ~= cw or oh ~= ch then
        win.buf.reposition(1, 1, cw, ch)
        if notify then sys.kernel.resume(win.proc, "term_resize") end
    end
end

------------------------------------------------------------------ windows
-- A window's terminal is a normal CC window object, wrapped so any drawing marks the screen dirty.
local function makeTerm(buf)
    local t = {}
    for k, f in pairs(buf) do
        if k:sub(1, 3) == "get" or k:sub(1, 2) == "is" then
            t[k] = f
        else
            t[k] = function(...)
                WM.dirty = true
                return f(...)
            end
        end
    end
    -- Programs must not move or hide their buffer themselves.
    t.reposition = function() end
    t.setVisible = function() end
    return t
end

-- The security box that's up, if any: it keeps the front and the keyboard.
local function modalWindow()
    local K = sys.kernel
    local o = K.modalOwner
    local d = o and o.dialog and K.procs[o.dialog]
    return d and d.status == "alive" and d.win or nil
end
WM.modalWindow = modalWindow

function WM.create(proc, o)
    o = type(o) == "table" and o or {}
    local function num(v, default, lo, hi) return clamp(math.floor(tonumber(v) or default), lo, hi) end
    local win = {
        id = nextId, proc = proc, state = "normal",
        title = type(o.title) == "string" and o.title or proc.name,
        minW = num(o.minW, 18, 12, W), minH = num(o.minH, 5, 4, D),
        fixed = o.resizable == false,
        -- "bare": no frame or title bar (Sticky Notes): the program draws everything, and
        -- dragging its top row moves the window. Not on the taskbar either.
        bare = o.style == "bare", game = o.game == true,
    }
    -- (it can still be resized with the bottom-right corner, which the program marks)
    if win.bare then win.fixed, win.noTaskbar, win.grip = true, true, o.resizable ~= false end
    nextId = nextId + 1
    -- On a big screen windows open a bit roomier than their standard size.
    -- (Not "exact" ones: programs added from Pastebin want a plain computer's 51x19.)
    local grow = (WM.big and not o.exact) and 1.3 or 1
    win.w = num((tonumber(o.w) or 40) * grow, 40, win.minW, W)
    win.h = num((tonumber(o.h) or 12) * grow, 12, win.minH, D)
    -- too big for this screen: it gets all of it instead. Where it fits, it stays
    -- exactly that size: old programs work out their screen once at the start, so
    -- making the window bigger only leaves the extra space blank (CCOthello)
    if o.exact then
        if (tonumber(o.w) or 0) > W or (tonumber(o.h) or 0) > D then o.maximised = true
        else win.fixed = true end
    end
    -- Open near the middle, stepping down and right for each window already open.
    local step = (#WM.stack % 4) * 2
    win.x = clamp(math.floor((W - win.w) / 2) + 1 + step - 2, 1, W - win.w + 1)
    win.y = clamp(math.floor((D - win.h) / 2) + step, 1, D - win.h + 1)
    if o.maximised and not win.fixed then win.state = "max" end
    local _, _, cw, ch = content(win)
    win.buf = window.create(native, 1, 1, cw, ch, false)
    win.term = makeTerm(win.buf)
    WM.stack[#WM.stack + 1] = win
    WM.active = win
    -- a new window can't open on top of a security box and take its keyboard
    local m = modalWindow()
    if m and m ~= win then WM.focusWindow(win) end
    WM.dirty = true
    return win
end

local function topVisible()
    for i = #WM.stack, 1, -1 do
        if WM.stack[i].state ~= "min" then return WM.stack[i] end
    end
end

function WM.destroy(win)
    for i, w in ipairs(WM.stack) do
        if w == win then table.remove(WM.stack, i) break end
    end
    if drag and drag.win == win then drag = nil end
    if mouseTarget == win then mouseTarget = nil end
    if WM.active == win then WM.active = topVisible() end
    if WM.full == win then WM.full = nil end
    WM.dirty = true
end

function WM.focusWindow(win)
    local m = modalWindow()
    if m and win ~= m then
        -- something else wants the front while Phoenix is asking: it waits underneath
        if win.state == "min" then win.state = win.restore or "normal" fitBuffer(win, true) end
        for i, w in ipairs(WM.stack) do if w == win then table.remove(WM.stack, i) break end end
        for i, w in ipairs(WM.stack) do
            if w == m then table.insert(WM.stack, i, win) break end
        end
        WM.active = m
        WM.dirty = true
        return
    end
    if win.state == "min" then
        win.state = win.restore or "normal"
        fitBuffer(win, true)
    end
    for i, w in ipairs(WM.stack) do
        if w == win then table.remove(WM.stack, i) break end
    end
    WM.stack[#WM.stack + 1] = win
    WM.active = win
    WM.dirty = true
end

function WM.minimise(win)
    win.restore = win.state
    win.state = "min"
    WM.active = topVisible()
    WM.dirty = true
end

function WM.toggleMax(win)
    if WM.full == win then return WM.toggleFull(win) end
    if win.fixed then return end
    win.state = isMax(win) and "normal" or "max"
    fitBuffer(win, true)
    WM.dirty = true
end

-- Full screen for games: the taskbar goes away and the window fills the whole screen,
-- title bar and all (so minimise, close and the button to come out stay on hand).
function WM.toggleFull(win)
    if WM.full == win then
        WM.full = nil
        win.state = win.fullPrev or "normal"
    else
        if WM.full then WM.toggleFull(WM.full) end
        if win.mon then WM.moveWindow(win, nil) end
        win.fullPrev = win.state == "max" and "max" or "normal"
        win.state = "max"
        WM.full = win
        WM.focusWindow(win)
    end
    fitBuffer(win, true)
    WM.invalidate()
    WM.dirty = true
end

-- a program setting its own window's size (Sticky Notes coming back at the size you left it)
function WM.setSize(win, w, h)
    if isMax(win) then return end
    local aw, ah = area(win)
    win.w = clamp(math.floor(w), win.minW, math.max(win.minW, aw - win.x + 1))
    win.h = clamp(math.floor(h), win.minH, math.max(win.minH, ah - win.y + 1))
    fitBuffer(win, false) -- the program asked, so it's running: it knows its size changed
    WM.dirty = true
end

function WM.setTitle(win, title)
    win.title = title
    WM.dirty = true
end

------------------------------------------------------------------ drawing
-- Is there an extended monitor for windows to go to?
-- The extended monitor on one side ("left" or "right"), or on either side if none given.
-- (A second monitor extended on the same side only shows a copy of the first.)
local function extendMon(pos)
    for _, m in pairs(WM.mons) do
        if m.mode == "extend" and not m.copyOf and (not pos or m.pos == pos) then return m end
    end
end

-- The title bar's buttons, right to left from the close button: { kind, label }.
-- With an extended monitor there's an arrow to send the window there (or back).
local function titleButtons(win)
    local list = { { "close", " \215 " } }
    if not win.fixed then list[#list + 1] = { "max", " " .. (isMax(win) and "\18" or "+") .. " " } end
    if win.game and not win.mon then list[#list + 1] = { "full", WM.full == win and " \25 " or " \24 " } end
    list[#list + 1] = { "min", " _ " }
    if win.mon then
        -- back to the main screen: the arrow points the way it's going
        list[#list + 1] = { "move", win.mon.pos == "left" and " \26 " or " \27 " }
    else
        if extendMon("right") then list[#list + 1] = { "moveR", " \26 " } end
        if extendMon("left") then list[#list + 1] = { "moveL", " \27 " } end
    end
    return list
end

local function titleRow(win, w)
    local active = win == WM.active
    local bg = hexOf[active and theme.titleActive or theme.titleInactive]
    local fg = hexOf[active and theme.titleActiveText or theme.titleInactiveText]
    local buttons = ""
    for _, b in ipairs(titleButtons(win)) do buttons = b[2] .. buttons end
    -- a narrow window can't fit every button: the ones on the left go (close stays)
    if #buttons > w then buttons = buttons:sub(#buttons - w + 1) end
    local room = w - #buttons
    local title = " " .. win.title
    if #title > room then title = title:sub(1, math.max(0, room - 1)) .. " " end
    title = title .. (" "):rep(room - #title)
    local closeBg = active and hexOf[theme.close] or bg
    return title .. buttons, fg:rep(w - 3) .. (active and "000" or fg:rep(3)), bg:rep(w - 3) .. closeBg:rep(3)
end

-- One screen row of a window: x, text, fg, bg (or nil if the window doesn't cover that row).
local function rowOf(win, y)
    local x, y0, w, h = outer(win)
    local ry = y - y0
    if ry < 0 or ry >= h then return nil end
    if win.bare then return x, win.buf.getLine(ry + 1) end
    if ry == 0 then return x, titleRow(win, w) end
    if isMax(win) then return x, win.buf.getLine(ry) end
    local edge = hexOf[win == WM.active and theme.titleActive or theme.titleInactive]
    local frame = hexOf[theme.frame]
    if ry == h - 1 then
        return x, "\138" .. ("\143"):rep(w - 2) .. "\133", frame:rep(w), edge:rep(w)
    end
    local t, f, b = win.buf.getLine(ry)
    return x, "\149" .. t .. "\149", edge .. f .. frame, frame .. b .. edge
end

local function splice(t, f, b, x, st, sf, sb, lim)
    lim = lim or W
    local n = #st
    local s, e = x, x + n - 1
    if e < 1 or s > lim then return t, f, b end
    local a, z = 1, n
    if s < 1 then a = 2 - s; s = 1 end
    if e > lim then z = n - (e - lim); e = lim end
    return t:sub(1, s - 1) .. st:sub(a, z) .. t:sub(e + 1),
        f:sub(1, s - 1) .. sf:sub(a, z) .. f:sub(e + 1),
        b:sub(1, s - 1) .. sb:sub(a, z) .. b:sub(e + 1)
end

function WM.invalidate()
    prev = {}
    WM.dirty = true
end

-- Build the frame and send changed rows to the screen.
function WM.flush()
    if not WM.dirty then return end
    WM.dirty = false
    local overlay, popup = WM.overlay, WM.popup
    local hideBar = fullOn()
    local bar = not overlay and not hideBar and sys.desktop.taskbar(B)
    local rows = {}
    for y = 1, H do
        local t, f, b
        if overlay then
            t, f, b = overlay.term.getLine(y)
        elseif y > D and not hideBar then
            local r = bar[y - D]
            t, f, b = r[1], r[2], r[3]
        else
            if y > D then t, f, b = (" "):rep(W), ("0"):rep(W), ("f"):rep(W) else t, f, b = sys.desktop.row(y) end
            for i = 1, #WM.stack do
                local win = WM.stack[i]
                if win.state ~= "min" and not win.mon then
                    local x, wt, wf, wb = rowOf(win, y)
                    if x then t, f, b = splice(t, f, b, x, wt, wf, wb) end
                end
            end
            if popup and y >= popup.y and y < popup.y + popup.h then
                t, f, b = splice(t, f, b, popup.x, popup.row(y - popup.y + 1))
            end
            local fly = popup and popup.flyout -- a sub-menu popping out of the menu
            if fly and y >= fly.y and y < fly.y + fly.h then
                t, f, b = splice(t, f, b, fly.x, fly.row(y - fly.y + 1))
            end
            local sw = WM.switcher
            if sw and y >= sw.y and y < sw.y + sw.h then
                t, f, b = splice(t, f, b, sw.x, sw.row(y - sw.y + 1))
            end
            local toast = WM.toast
            if toast then
                local tx, ty = W - toast.w, D - toast.h + 1
                if y >= ty then t, f, b = splice(t, f, b, tx, toast.row(y - ty + 1)) end
            end
        end
        rows[y] = { t, f, b }
        local p = prev[y]
        if not p or p[1] ~= t or p[2] ~= f or p[3] ~= b then
            native.setCursorPos(1, y)
            native.blit(t, f, b)
            prev[y] = { t, f, b }
        end
    end
    for _, m in pairs(WM.mons) do if not m.copyOf then pcall(WM.drawMonitor, m, rows, overlay) end end
    -- a second monitor extended on the same side shows what the first one does
    for _, m in pairs(WM.mons) do
        local src = m.copyOf and WM.mons[m.copyOf]
        if src and not WM.identifying then pcall(WM.copyMonitor, m, src) end
    end
    -- Show the text cursor of whatever has keyboard focus.
    local buf, ox, oy, cw, ch
    if overlay then
        buf, ox, oy, cw, ch = overlay.term, 1, 1, W, H
    elseif WM.active and not popup then
        buf = WM.active.buf
        ox, oy, cw, ch = content(WM.active)
        -- the window with the keyboard is on a monitor: its cursor shows there
        local m = WM.active.mon
        if m then
            native.setCursorBlink(false)
            pcall(function()
                if buf.getCursorBlink() then
                    local cx, cy = buf.getCursorPos()
                    m.t.setCursorPos(ox + cx - 1, oy + cy - 1)
                    m.t.setTextColour(buf.getTextColour())
                    m.t.setCursorBlink(true)
                else
                    m.t.setCursorBlink(false)
                end
            end)
            return
        end
    end
    for _, m in pairs(WM.mons) do pcall(m.t.setCursorBlink, false) end
    -- On CraftOS-PC for phones and tablets, open the on-screen keyboard while a
    -- text box has the cursor, and put it away again afterwards.
    if sys.touch and mobile.openKeyboard then
        -- only when that changes, so the app's own keyboard button can still open it by hand
        local typing = buf ~= nil and buf.getCursorBlink() == true
        if typing ~= WM.wasTyping then
            WM.wasTyping = typing
            pcall(mobile.openKeyboard, typing)
        end
    end
    if buf and buf.getCursorBlink() then
        local cx, cy = buf.getCursorPos()
        local sx, sy = ox + cx - 1, oy + cy - 1
        if cx >= 1 and cx <= cw and cy >= 1 and cy <= ch and sx >= 1 and sx <= W and sy >= 1 and sy <= (overlay and H or D) then
            native.setCursorPos(sx, sy)
            native.setTextColour(buf.getTextColour())
            native.setCursorBlink(true)
            return
        end
    end
    native.setCursorBlink(false)
end

------------------------------------------------------------------ input
local function windowAt(x, y, mon)
    for i = #WM.stack, 1, -1 do
        local win = WM.stack[i]
        if win.state ~= "min" and win.mon == mon then
            local wx, wy, w, h = outer(win)
            if x >= wx and x < wx + w and y >= wy and y < wy + h then return win end
        end
    end
end

-- Something dragged out of one window and let go over another (files between two
-- Files windows): the window under (x, y) of win's own area, and where in its area.
function WM.dropTarget(win, x, y)
    local cx, cy = content(win)
    local ax, ay = cx + x - 1, cy + y - 1
    local target = windowAt(ax, ay, win.mon)
    -- let go over the bare desktop (not the taskbar, not a monitor)
    if not target and not win.mon and ax >= 1 and ax <= W and ay >= 1 and ay <= D then return "desktop" end
    if not target or target == win then return nil end
    local tx, ty, tw, th = content(target)
    if ax < tx or ay < ty or ax >= tx + tw or ay >= ty + th then return nil end
    return target, ax - tx + 1, ay - ty + 1
end

-- The window at a point on the main screen and where that is in its own area
-- (for dropping desktop icons into a window), or nil.
function WM.contentAt(x, y)
    local win = windowAt(x, y)
    if not win then return nil end
    local tx, ty, tw, th = content(win)
    if x < tx or y < ty or x >= tx + tw or y >= ty + th then return nil end
    return win, x - tx + 1, y - ty + 1
end

-- What part of a window is at a screen position.
local function part(win, x, y)
    local wx, wy, w, h = outer(win)
    local rx, ry = x - wx, y - wy
    if win.bare and win.grip and x == win.x + win.w - 1 and y == win.y + win.h - 1 then return "resize" end
    if win.bare then return "content" end
    if ry == 0 then
        local n = w
        for _, b in ipairs(titleButtons(win)) do
            n = n - #b[2]
            if rx >= n then return b[1] end
        end
        return "title"
    end
    if isMax(win) then return "content" end
    if ry == h - 1 then
        if win.fixed then return "frame" end
        return rx >= w - 2 and "resize" or "resize-h"
    end
    if rx == w - 1 then return win.fixed and "frame" or "resize-w" end
    if rx == 0 then return "frame" end
    return "content"
end

local deskMouse = false -- the mouse went down on the desktop (for dragging icons)

local function toProc(win, name, a, x, y)
    local cx, cy = content(win)
    sys.kernel.resume(win.proc, name, a, x - cx + 1, y - cy + 1)
end

local function mouse(name, a, x, y)
    if name == "mouse_drag" then
        if drag then
            local win = drag.win
            if drag.pending then
                -- it's a drag after all: the program doesn't get the rest of it
                drag.pending, mouseTarget = nil, nil
            end
            if drag.mode == "unmax" then
                -- dragging a maximised window's title bar: back to its normal size,
                -- under the pointer, and carry on moving it
                if y == drag.sy and math.abs(x - drag.sx) < 2 then return end
                WM.toggleMax(win)
                win.x = clamp(x - math.floor(win.w / 2), 3 - win.w, W - 2)
                win.y = clamp(y, 1, D)
                drag = { win = win, mode = "move", ox = x - win.x, oy = 0 }
                WM.dirty = true
            elseif drag.mode == "move" then
                win.x = clamp(x - drag.ox, 3 - win.w, W - 2)
                win.y = clamp(y - drag.oy, 1, D)
                -- pushed off the side an extended monitor is on: carry on over there
                local right, left = x >= W and extendMon("right"), x <= 1 and extendMon("left")
                if right then
                    drag = nil
                    WM.moveWindow(win, right, "left")
                elseif left then
                    drag = nil
                    WM.moveWindow(win, left, "right")
                end
            else
                if drag.rw then win.w = clamp(x - win.x + 1, win.minW, math.max(win.minW, W - win.x + 1)) end
                if drag.rh then win.h = clamp(y - win.y + 1, win.minH, math.max(win.minH, D - win.y + 1)) end
                fitBuffer(win, true)
            end
        elseif mouseTarget then
            toProc(mouseTarget, name, a, x, y)
        elseif deskMouse then
            sys.desktop.drag(x, y) -- moving a desktop icon
        end
        return
    elseif name == "mouse_up" then
        if drag and drag.pending and mouseTarget then toProc(mouseTarget, name, a, x, y) end
        -- let go of a window at the very top of the screen: maximise it, like Windows
        if drag and drag.mode == "move" and not drag.pending and y <= 1 and not isMax(drag.win) then WM.toggleMax(drag.win) end
        if drag then drag = nil
        elseif mouseTarget then toProc(mouseTarget, name, a, x, y)
        elseif deskMouse then sys.desktop.release(x, y) end
        mouseTarget, deskMouse = nil, false
        return
    elseif name == "mouse_scroll" then
        -- a long Start menu or flyout scrolls
        local pop = WM.popup
        if pop then
            local fly = pop.flyout
            if fly and fly.scroll and x >= fly.x and x < fly.x + fly.w and y >= fly.y and y < fly.y + fly.h then
                fly.scroll(a)
            elseif pop.scroll and x >= pop.x and x < pop.x + pop.w and y >= pop.y and y < pop.y + pop.h then
                pop.scroll(a)
            end
            WM.dirty = true
            return
        end
        local win = not WM.popup and (y <= D or fullOn()) and windowAt(x, y)
        if win and part(win, x, y) == "content" then toProc(win, name, a, x, y) end
        return
    end

    -- mouse_click
    drag, mouseTarget, deskMouse = nil, nil, false
    local toast = WM.toast
    if toast then
        local tx, ty = W - toast.w, D - toast.h + 1
        if x >= tx and x < tx + toast.w and y >= ty and y <= D then
            if WM.popup then WM.popup.close() end
            toast.click(x - tx + 1, y - ty + 1)
            return
        end
    end
    local popup = WM.popup
    if popup then
        local fly = popup.flyout
        if fly and x >= fly.x and x < fly.x + fly.w and y >= fly.y and y < fly.y + fly.h then
            fly.click(a, x - fly.x + 1, y - fly.y + 1)
            return
        end
        if x >= popup.x and x < popup.x + popup.w and y >= popup.y and y < popup.y + popup.h then
            popup.click(a, x - popup.x + 1, y - popup.y + 1)
            return
        end
        popup.close()
        if y > D then return end -- a click on the taskbar just closes the menu
    end
    if y > D and not fullOn() then
        sys.desktop.taskbarClick(a, x, y - D)
        return
    end
    local win = windowAt(x, y)
    if not win then
        if WM.active then WM.active = nil end
        deskMouse = a == 1
        sys.desktop.click(a, x, y)
        return
    end
    if win ~= WM.active or WM.stack[#WM.stack] ~= win then WM.focusWindow(win) end
    local where = part(win, x, y)
    if where == "content" then
        mouseTarget = win
        toProc(win, name, a, x, y)
        -- a frameless window moves when its top row is dragged (a tap there still
        -- reaches the program, for its own buttons)
        if win.bare and y == win.y and a == 1 then
            drag = { win = win, mode = "move", ox = x - win.x, oy = 0, pending = true }
        end
    elseif where == "close" then
        sys.kernel.kill(win.proc)
    elseif where == "max" then
        WM.toggleMax(win)
    elseif where == "min" then
        WM.minimise(win)
    elseif where == "full" then
        WM.toggleFull(win)
    elseif where == "move" then
        WM.moveWindow(win, nil)
    elseif where == "moveR" then
        WM.moveWindow(win, extendMon("right"), "left")
    elseif where == "moveL" then
        WM.moveWindow(win, extendMon("left"), "right")
    elseif where == "title" then
        local now = os.epoch("utc")
        if lastTitleClick and lastTitleClick.win == win and now - lastTitleClick.at < 500 then
            lastTitleClick = nil
            WM.toggleMax(win)
        else
            lastTitleClick = { win = win, at = now }
            if a == 1 then
                if WM.full == win then drag = nil -- full screen: the title bar stays put
                elseif isMax(win) then drag = { win = win, mode = "unmax", sx = x, sy = y }
                else drag = { win = win, mode = "move", ox = x - win.x, oy = y - win.y } end
            end
        end
    elseif where == "resize" or where == "resize-w" or where == "resize-h" then
        drag = { win = win, mode = "resize", rw = where ~= "resize-h", rh = where ~= "resize-w" }
    end
end

-- Alt+Tab (or Ctrl+Tab, since a PC usually keeps Alt+Tab for itself): hold the key,
-- tap Tab to step through the windows, newest first, and let go to switch to one.
-- Modifier keys held down, and when they were pressed. Minecraft can swallow a key's
-- release, so a press only counts for a little while: a lost release can't leave
-- Ctrl "stuck" (which used to keep the switcher up, and Tab switching windows).
local held = {}
local HOLD = 1500 -- milliseconds a modifier press counts for
local function isHeld(k) return held[k] and os.epoch("utc") - held[k] < HOLD end
local function modDown() return isHeld(keys.leftAlt) or isHeld(keys.rightAlt) or isHeld(keys.leftCtrl) or isHeld(keys.rightCtrl) end

local function switcherWindows()
    local list = {}
    for i = #WM.stack, 1, -1 do
        local w = WM.stack[i]
        if not w.mon and not w.hidden then list[#list + 1] = w end
    end
    return list
end

local function openSwitcher()
    local wins = switcherWindows()
    if #wins < 2 then return false end
    local sw = { wins = wins, sel = 2 }
    local longest = 16
    for _, w in ipairs(wins) do longest = math.max(longest, #(w.title or "")) end
    sw.w = math.min(W - 4, longest + 6)
    sw.h = math.min(#wins, D - 4) + 2
    sw.x = math.floor((W - sw.w) / 2) + 1
    sw.y = math.max(1, math.floor((D - sw.h) / 2) + 1)
    sw.row = function(r)
        local wd = sw.w
        if r == 1 then
            local t = (" Switch to"):sub(1, wd)
            return t .. (" "):rep(wd - #t), ("0"):rep(wd), ("b"):rep(wd)
        elseif r == sw.h then
            local t = (" Let go to switch"):sub(1, wd)
            return t .. (" "):rep(wd - #t), ("8"):rep(wd), ("7"):rep(wd)
        end
        -- keep the picked one on screen when there are more windows than rows
        local rows = sw.h - 2
        local first = math.max(1, math.min(sw.sel - rows + 1, #sw.wins - rows + 1))
        local w = sw.wins[first + r - 2]
        if not w then return (" "):rep(wd), ("0"):rep(wd), ("7"):rep(wd) end
        local pick = (first + r - 2) == sw.sel
        local mark = w.state == "min" and "\25 " or "  "
        local t = (mark .. (w.title or "?")):sub(1, wd - 1)
        t = t .. (" "):rep(wd - #t)
        return t, (w.state == "min" and not pick and "8" or "0"):rep(wd), (pick and "b" or "7"):rep(wd)
    end
    WM.switcher = sw
    return true
end

-- Close the switcher, switching to the picked window if `go`; either way, forget which
-- keys were held, so nothing is left in a bad state.
local function closeSwitcher(go)
    local sw = WM.switcher
    if not sw then return end
    WM.switcher = nil
    held = {}
    WM.dirty = true
    local w = go and sw.wins[sw.sel]
    if not w then return end
    for _, s in ipairs(WM.stack) do
        if s == w then WM.focusWindow(w) break end -- still open
    end
end

-- Switch after a moment with no Tab press, even if the release of Ctrl never arrives.
local function armSwitcher()
    local sw = WM.switcher
    if not sw then return end
    sw.timer = sys.kernel.after(HOLD / 1000, function()
        if WM.switcher == sw then closeSwitcher(true) end
    end)
end

-- A click on the switcher: a window in the list switches to it; anywhere else closes it.
local function switcherClick(x, y)
    local sw = WM.switcher
    local r = y - sw.y + 1
    if x >= sw.x and x < sw.x + sw.w and r >= 2 and r < sw.h then
        local rows = sw.h - 2
        local first = math.max(1, math.min(sw.sel - rows + 1, #sw.wins - rows + 1))
        local i = first + r - 2
        if sw.wins[i] then sw.sel = i closeSwitcher(true) return end
    end
    closeSwitcher(false)
end

function WM.input(name, a, b, c)
    WM.dirty = true
    local modifier = a == keys.leftAlt or a == keys.rightAlt or a == keys.leftCtrl or a == keys.rightCtrl
        or a == keys.leftShift or a == keys.rightShift
    if name == "key" and modifier then
        held[a] = os.epoch("utc")
    elseif name == "key_up" and held[a] then
        held[a] = nil
        if WM.switcher and not modDown() then closeSwitcher(true) end
    end
    if name == "key" and a == keys.tab and modDown() and not WM.overlay and not WM.popup then
        if WM.switcher then
            local n = #WM.switcher.wins
            local back = isHeld(keys.leftShift) or isHeld(keys.rightShift)
            WM.switcher.sel = (WM.switcher.sel - 1 + (back and -1 or 1)) % n + 1
            -- still holding Ctrl: keep it counting as held
            for k in pairs(held) do held[k] = os.epoch("utc") end
            armSwitcher()
            return
        end
        if openSwitcher() then armSwitcher() return end
    end
    if WM.switcher then
        if name == "mouse_click" then switcherClick(b, c) return end
        -- any other key closes it (Esc included), without switching
        if name == "key" and not modifier then closeSwitcher(false) return end
        if name:sub(1, 5) == "mouse" or name == "key" or name == "char" then return end
    end
    if WM.overlay then
        WM.overlay.event(name, a, b, c)
    elseif name:sub(1, 5) == "mouse" then
        mouse(name, a, b, c)
    elseif name == "terminate" then
        -- Ctrl+T asks the program in front to stop; Phoenix itself never terminates.
        if WM.active then sys.kernel.resume(WM.active.proc, "terminate") end
    elseif WM.popup then
        if name == "key" then WM.popup.key(a)
        elseif name == "char" and WM.popup.char then WM.popup.char(a)
        elseif name == "paste" and WM.popup.char then WM.popup.char(a) end
    elseif WM.active then
        sys.kernel.resume(WM.active.proc, name, a, b, c)
    end
end

------------------------------------------------------------------ system screens and dialogs
-- A full-screen buffer for the login, lock and setup screens.
function WM.newOverlay(event)
    return { term = makeTerm(window.create(native, 1, 1, W, H, false)), event = event }
end

function WM.size() return W, H end
-- The last screen row above the taskbar, and the taskbar's height.
function WM.desk() return D, B end

-- Everything that popped up this session, newest first, for the notification centre
-- (the bell on the taskbar). Cleared at sign-out.
WM.log, WM.unread = {}, 0
function WM.remember(title, text)
    table.insert(WM.log, 1, { title = title, text = text or "", time = os.epoch("utc") })
    while #WM.log > 30 do table.remove(WM.log) end
    WM.unread = WM.unread + 1
    WM.dirty = true
end

-- A small message window owned by the system.
function WM.alert(title, text, maxLines)
    if not sys.kernel.session then return end
    WM.remember(title, text)
    local ui = sys.ui
    local lines = ui.wrap(text, 34)
    maxLines = math.min(maxLines or 8, math.max(3, D - 7))
    while #lines > maxLines do lines[#lines] = nil end
    -- Always spawned as the system, even if a program's call led here.
    sys.kernel.privileged(sys.kernel.spawn, {
        name = "Message", system = true,
        window = { title = title, w = 38, h = #lines + 6, resizable = false },
        fn = function()
            local t = term.current()
            local w, h = t.getSize()
            local form = ui.form(t)
            for i, l in ipairs(lines) do form:add(ui.label({ x = 2, y = 1 + i, text = l })) end
            form:add(ui.button({
                x = math.floor((w - 8) / 2) + 1, y = h - 1, w = 8, text = "OK",
                bg = colors.blue, fg = colors.white, onClick = function() form.done = true end,
            }))
            ui.run(form)
        end,
    })
end

-- A notification box in the bottom-right corner, just above the taskbar.
-- It stays until a button (or the X) is clicked; it doesn't take the keyboard.
--   WM.notify({ title = "...", text = "...", buttons = { { "Update", fn }, { "Later" } } })
-- Each button closes the box, then runs its function (if it has one).
function WM.notify(n)
    local ui = sys.ui
    if not n.noLog then WM.remember(n.title, n.text) end
    local hex = hexOf
    local w = math.min(W - 2, math.max(30, #n.title + 6))
    local lines = ui.wrap(n.text or "", w - 4)
    local h = #lines + ((n.buttons and #n.buttons > 0) and 4 or 2)
    local buttons, bx = {}, w
    for i = #(n.buttons or {}), 1, -1 do
        local b = n.buttons[i]
        local label = " " .. b[1] .. " "
        bx = bx - #label - 1
        buttons[i] = { x = bx, label = label, fn = b[2], primary = i == 1 }
    end
    local toast = { w = w, h = h, title = n.title }
    local function close()
        if WM.toast == toast then WM.toast = nil end
        WM.dirty = true
    end
    toast.close = close
    function toast.row(i)
        local white, black = hex[theme.menu], hex[theme.menuText]
        if i == 1 then
            local t = ui.fit(" " .. n.title, w - 3) .. " \215 "
            return t, ("0"):rep(w), hex[theme.titleActive]:rep(w - 3) .. hex[theme.close]:rep(3)
        end
        local line = lines[i - 1]
        if line then return ui.fit("  " .. line, w), black:rep(w), white:rep(w) end
        if i == h - 1 and #buttons > 0 then
            local t, f, b = (" "):rep(w), black:rep(w), white:rep(w)
            for _, btn in ipairs(buttons) do
                local fg = btn.primary and hex[colors.white] or black
                local bg = btn.primary and hex[theme.titleActive] or hex[colors.lightGray]
                local s, e = btn.x, btn.x + #btn.label - 1
                t = t:sub(1, s - 1) .. btn.label .. t:sub(e + 1)
                f = f:sub(1, s - 1) .. fg:rep(#btn.label) .. f:sub(e + 1)
                b = b:sub(1, s - 1) .. bg:rep(#btn.label) .. b:sub(e + 1)
            end
            return t, f, b
        end
        return (" "):rep(w), black:rep(w), white:rep(w)
    end
    function toast.click(x, y)
        if y == 1 and x >= w - 2 then close() return end
        if y ~= h - 1 then return end
        for _, btn in ipairs(buttons) do
            if x >= btn.x and x < btn.x + #btn.label then
                close()
                if btn.fn then btn.fn() end
                return
            end
        end
    end
    WM.toast = toast
    WM.dirty = true
    return toast
end

-- Blank the screen with one line of text (shutting down, restarting).
function WM.splash(text)
    native.setBackgroundColour(theme.desktop)
    native.setTextColour(colors.white)
    native.clear()
    native.setCursorPos(math.floor((W - #text) / 2) + 1, math.floor(H / 2))
    native.write(text)
    native.setCursorBlink(false)
    prev = {}
end

function WM.resize()
    layout()
    for _, win in ipairs(WM.stack) do
        if not isMax(win) and not win.mon then
            win.w, win.h = math.min(win.w, W), math.min(win.h, D)
            win.x, win.y = clamp(win.x, 3 - win.w, W - 2), clamp(win.y, 1, D)
        end
        fitBuffer(win, true)
    end
    if WM.overlay and WM.overlay.resize then WM.overlay.resize() end
    sys.desktop.refresh()
    WM.invalidate()
end

------------------------------------------------------------------ monitors
local SCALES = { 5, 4.5, 4, 3.5, 3, 2.5, 2, 1.5, 1, 0.5 }

-- Monitors attached right now: { side = true }
local function attachedMonitors()
    local out = {}
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "monitor" then out[side] = true end
    end
    return out
end

-- Read /etc/display.cfg and set every attached monitor up to match. Called at start,
-- when monitors come and go, and when Settings > Display changes something.
function WM.setupMonitors()
    local cfg = sys.kernel.displayConfig()
    local here = attachedMonitors()
    for side in pairs(here) do
        local c = cfg[side]
        local mode = type(c) == "table" and c.mode or "off"
        if mode ~= "mirror" and mode ~= "extend" then mode = "off" end -- (an old "app" setting counts as off)
        local t = peripheral.wrap(side)
        if mode ~= "off" and t and t.isColour() then
            local m = WM.mons[side] or {}
            local was = m.mode
            m.side, m.mode, m.t = side, mode, t
            m.pos = c.pos == "left" and "left" or "right"
            -- mirror: the biggest text that still fits the whole screen; otherwise as much room as possible
            local scale = 0.5
            if mode == "mirror" then
                for _, sc in ipairs(SCALES) do
                    t.setTextScale(sc)
                    local mw, mh = t.getSize()
                    if mw >= W and mh >= H then scale = sc break end
                end
            end
            t.setTextScale(scale)
            m.w, m.h = t.getSize()
            m.ox, m.oy = math.max(0, math.floor((m.w - W) / 2)), math.max(0, math.floor((m.h - H) / 2))
            for i = 0, 15 do t.setPaletteColour(2 ^ i, native.getPaletteColour(2 ^ i)) end
            t.setBackgroundColour(colors.black)
            t.clear()
            m.prev = {}
            WM.mons[side] = m
            -- windows that were on it (if it's stopped being a desktop) come back
            if was and was ~= mode then
                for _, win in ipairs(WM.stack) do
                    if win.mon == m then WM.moveWindow(win, nil) end
                end
            end
            -- keep windows inside it if it got smaller
            for _, win in ipairs(WM.stack) do
                if win.mon == m and not isMax(win) then
                    win.w, win.h = math.min(win.w, m.w), math.min(win.h, m.h)
                    win.x, win.y = clamp(win.x, 1, m.w - win.w + 1), clamp(win.y, 1, m.h - win.h + 1)
                end
                if win.mon == m then fitBuffer(win, true) end
            end
        elseif WM.mons[side] then
            WM.dropMonitor(side)
            if t then pcall(t.setBackgroundColour, colors.black) pcall(t.clear) end
        end
    end
    for side in pairs(WM.mons) do
        if not here[side] then WM.dropMonitor(side) end
    end
    -- Only one extended desktop per side: any other monitor set to extend on the same
    -- side shows a copy of the first (by name order), so it's still useful.
    local sides = {}
    for side in pairs(WM.mons) do sides[#sides + 1] = side end
    table.sort(sides)
    local first = {}
    for _, side in ipairs(sides) do
        local m = WM.mons[side]
        local was = m.copyOf
        m.copyOf = nil
        if m.mode == "extend" then
            if first[m.pos] then m.copyOf = first[m.pos] else first[m.pos] = side end
        end
        if m.copyOf and not was then
            for _, win in ipairs(WM.stack) do
                if win.mon == m then WM.moveWindow(win, nil) end
            end
        end
        if m.copyOf ~= was then m.prev = {} end
    end
    WM.dirty = true
end

-- A monitor says it's changed size. Setting its text scale (which Phoenix does when
-- setting it up) says that too, so only set up again if the size really changed,
-- or it would go round in circles.
function WM.monitorResized(side)
    local m = WM.mons[side]
    if not m then return end
    local w, h = m.t.getSize()
    if w ~= m.w or h ~= m.h then WM.setupMonitors() end
end

-- A monitor's gone (or been switched off): its windows come back to the main screen.
function WM.dropMonitor(side)
    local m = WM.mons[side]
    if not m then return end
    WM.mons[side] = nil
    for _, win in ipairs(WM.stack) do
        if win.mon == m then
            WM.moveWindow(win, nil)
        end
    end
end

-- Send a window to a monitor (or back to the main screen with m = nil). from: which
-- edge it comes in from when dragged across ("left" / "right"), else it's centred.
function WM.moveWindow(win, m, from)
    if m and m.mode ~= "extend" then return end
    if m and WM.full == win then WM.toggleFull(win) end
    local aw, ah = m and m.w or W, m and m.h or D
    win.mon = m
    if win.state == "max" then win.state = "normal" end
    if win.state == "min" then win.state = "normal" end
    win.w, win.h = clamp(win.w, win.minW, aw), clamp(win.h, win.minH, ah)
    if from == "left" then win.x = 1
    elseif from == "right" then win.x = aw - win.w + 1
    else win.x = math.floor((aw - win.w) / 2) + 1 end
    win.y = clamp(win.y, 1, ah - win.h + 1)
    if not from then win.y = math.floor((ah - win.h) / 2) + 1 end
    fitBuffer(win, true)
    WM.focusWindow(win)
    WM.dirty = true
end

-- Draw one monitor. rows: the main screen's rows this frame (for mirroring).
-- Copy what one monitor shows onto another (cut or padded to fit).
function WM.copyMonitor(m, src)
    local t, prevM = m.t, m.prev
    local blankT, blankF, blankB = (" "):rep(m.w), ("0"):rep(m.w), ("f"):rep(m.w)
    for y = 1, m.h do
        local r = src.prev[y]
        local rt, rf, rb = blankT, blankF, blankB
        if r then
            rt = (r[1] .. blankT):sub(1, m.w)
            rf = (r[2] .. blankF):sub(1, m.w)
            rb = (r[3] .. blankB):sub(1, m.w)
        end
        local p = prevM[y]
        if not p or p[1] ~= rt or p[2] ~= rf or p[3] ~= rb then
            t.setCursorPos(1, y)
            t.blit(rt, rf, rb)
            prevM[y] = { rt, rf, rb }
        end
    end
end

-- Identify (Settings > Display): every monitor shows its name for a few seconds,
-- big and blue, so you can tell which is which.
function WM.identify(seconds)
    local K = sys.kernel
    WM.identifying = os.clock() + (seconds or 3)
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "monitor" then
            pcall(function()
                local t = peripheral.wrap(side)
                local w, h = t.getSize()
                local name = K.deviceName(side) or side
                t.setBackgroundColour(colors.blue)
                t.clear()
                t.setTextColour(colors.white)
                local lines = { name }
                if name ~= side then lines[2] = "(" .. side .. ")" end
                local y = math.floor((h - #lines) / 2) + 1
                for i, l in ipairs(lines) do
                    l = l:sub(1, w)
                    t.setCursorPos(math.floor((w - #l) / 2) + 1, y + i - 1)
                    t.write(l)
                end
            end)
        end
    end
    sys.kernel.after(seconds or 3, function()
        WM.identifying = nil
        for side, m in pairs(WM.mons) do m.prev = {} end
        -- monitors Phoenix isn't using go back to blank
        for _, side in ipairs(peripheral.getNames()) do
            if peripheral.getType(side) == "monitor" and not WM.mons[side] then
                pcall(function() local t = peripheral.wrap(side) t.setBackgroundColour(colors.black) t.clear() end)
            end
        end
        WM.dirty = true
    end)
end

function WM.drawMonitor(m, rows, overlay)
    if WM.identifying then return end
    local t, prevM = m.t, m.prev
    local function put(y, rt, rf, rb)
        local p = prevM[y]
        if not p or p[1] ~= rt or p[2] ~= rf or p[3] ~= rb then
            t.setCursorPos(1, y)
            t.blit(rt, rf, rb)
            prevM[y] = { rt, rf, rb }
        end
    end
    local blank = function(c) return (" "):rep(m.w), ("0"):rep(m.w), c:rep(m.w) end
    if m.mode == "mirror" then
        -- the gap round the copy (CC's text sizes go up in steps, so it rarely fits
        -- exactly) is filled with the desktop's own background (the wallpaper's corner,
        -- or the sign-in screen's), so it looks framed, not lost
        local edge
        if overlay then
            edge = rows[1] and rows[1][3]:sub(1, 1)
        else
            local _, _, db = sys.desktop.row(1)
            edge = db and db:sub(1, 1)
        end
        if not edge or edge == "" then edge = "f" end
        for y = 1, m.h do
            local r = rows[y - m.oy]
            if r then
                local rt, rf, rb = blank(edge)
                rt, rf, rb = splice(rt, rf, rb, m.ox + 1, r[1], r[2], r[3], m.w)
                put(y, rt, rf, rb)
            else
                put(y, blank(edge))
            end
        end
        return
    end
    -- a desktop of its own (extend)
    local K = sys.kernel
    local bg = hexOf[K.session and K.getSetting("desktop.colour", theme.desktop) or theme.desktop] or "b"
    local hint = "Phoenix OS"
    -- an extended monitor gets the user's wallpaper too (worked out once per size and picture)
    local wpRows
    if m.mode == "extend" and K.session then
        local wp = K.getSetting("desktop.wallpaper", "logo")
        if wp ~= "solid" then
            local key = wp .. m.w .. "x" .. m.h
            if m.wpKey ~= key then
                local ok, r = pcall(sys.wallpaper.render, wp, m.w, m.h)
                m.wpKey, m.wpRows = key, ok and r or nil
            end
            wpRows = m.wpRows
        end
    end
    for y = 1, m.h do
        local rt, rf, rb = blank(bg)
        local wr = wpRows and wpRows[y]
        if wr then rt, rf, rb = wr[1], wr[2], wr[3] end
        if hint and not wpRows and y == m.h then
            local x = m.w - #hint
            rt, rf, rb = splice(rt, rf, rb, x, hint, ("8"):rep(#hint), bg:rep(#hint), m.w)
        end
        if not overlay then
            for i = 1, #WM.stack do
                local win = WM.stack[i]
                if win.mon == m and win.state ~= "min" then
                    local x, wt, wf, wb = rowOf(win, y)
                    if x then rt, rf, rb = splice(rt, rf, rb, x, wt, wf, wb, m.w) end
                end
            end
        end
        put(y, rt, rf, rb)
    end
end

-- A tap on a monitor Phoenix is using. Returns true if it was one of ours.
function WM.monitorTouch(side, x, y)
    local m = WM.mons[side]
    if not m then return false end
    WM.dirty = true
    if m.mode == "mirror" then
        local sx, sy = x - m.ox, y - m.oy
        if sx >= 1 and sx <= W and sy >= 1 and sy <= H then
            WM.input("mouse_click", 1, sx, sy)
            WM.input("mouse_up", 1, sx, sy)
        end
        return true
    end
    if WM.overlay or not sys.kernel.session then return true end
    if WM.popup then WM.popup.close() end
    local win = windowAt(x, y, m)
    if not win then
        WM.active = nil
        return true
    end
    if win ~= WM.active or WM.stack[#WM.stack] ~= win then WM.focusWindow(win) end
    local where = part(win, x, y)
    if where == "content" then
        toProc(win, "mouse_click", 1, x, y)
        toProc(win, "mouse_up", 1, x, y)
    elseif where == "close" then
        sys.kernel.kill(win.proc)
    elseif where == "max" then
        WM.toggleMax(win)
    elseif where == "min" then
        WM.minimise(win)
    elseif where == "move" then
        WM.moveWindow(win, nil)
    end
    return true
end

-- Every monitor goes dark: when the computer switches off (a monitor keeps showing
-- the last thing drawn on it otherwise) and at start-up, until Phoenix sets them up.
function WM.blankMonitors()
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "monitor" then
            pcall(function()
                local m = peripheral.wrap(name)
                m.setBackgroundColour(colors.black)
                m.clear()
                m.setCursorBlink(false)
            end)
        end
    end
end

function WM.init()
    WM.blankMonitors()
    layout()
    for colour, rgb in pairs(theme.palette) do native.setPaletteColour(colour, rgb) end
    native.setBackgroundColour(colors.black)
    native.clear()
    WM.invalidate()
end

return WM
