-- Minesweeper. Tap a square to dig; the numbers say how many mines touch it. Flag
-- the mines: switch to Flag (the button at the top) and tap, or right-click. Dig
-- every square that isn't a mine to win. The first square you dig is never a mine.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)

local LEVELS = {
    { name = "Easy", w = 9, h = 9, mines = 10 },
    { name = "Medium", w = 16, h = 12, mines = 30 },
}
local level = tonumber(settings.get("mines.level")) or 1
if not LEVELS[level] then level = 1 end

local board, state, flags, started, finished, timeStart, timeEnd, flagMode, lostAt
local NUM = { colors.blue, colors.green, colors.red, colors.purple, colors.brown, colors.cyan, colors.black, colors.gray }

local function new()
    local L = LEVELS[level]
    board, state = {}, {}
    for y = 1, L.h do
        board[y], state[y] = {}, {}
        for x = 1, L.w do board[y][x], state[y][x] = 0, "hidden" end
    end
    flags, started, finished, timeStart, timeEnd, lostAt = 0, false, nil, nil, nil, nil
end

local function around(x, y, fn)
    local L = LEVELS[level]
    for dy = -1, 1 do
        for dx = -1, 1 do
            local nx, ny = x + dx, y + dy
            if (dx ~= 0 or dy ~= 0) and nx >= 1 and ny >= 1 and nx <= L.w and ny <= L.h then fn(nx, ny) end
        end
    end
end

-- Mines go down after the first dig, never on or next to that square.
local function plant(sx, sy)
    local L = LEVELS[level]
    local spots = {}
    for y = 1, L.h do
        for x = 1, L.w do
            if math.abs(x - sx) > 1 or math.abs(y - sy) > 1 then spots[#spots + 1] = { x, y } end
        end
    end
    for _ = 1, math.min(L.mines, #spots) do
        local s = table.remove(spots, math.random(#spots))
        board[s[2]][s[1]] = -1
    end
    for y = 1, L.h do
        for x = 1, L.w do
            if board[y][x] ~= -1 then
                local n = 0
                around(x, y, function(nx, ny) if board[ny][nx] == -1 then n = n + 1 end end)
                board[y][x] = n
            end
        end
    end
    started, timeStart = true, os.epoch("utc")
end

local function won()
    local L = LEVELS[level]
    for y = 1, L.h do
        for x = 1, L.w do
            if board[y][x] ~= -1 and state[y][x] ~= "open" then return false end
        end
    end
    return true
end

local function dig(x, y)
    if finished or state[y][x] ~= "hidden" then return end
    if not started then plant(x, y) end
    if board[y][x] == -1 then
        finished, lostAt, timeEnd = "lost", { x, y }, os.epoch("utc")
        return
    end
    -- open it, and everything around any empty square (flood fill)
    local todo = { { x, y } }
    while #todo > 0 do
        local p = table.remove(todo)
        local px, py = p[1], p[2]
        if state[py][px] == "hidden" then
            state[py][px] = "open"
            if board[py][px] == 0 then around(px, py, function(nx, ny) todo[#todo + 1] = { nx, ny } end) end
        end
    end
    if won() then
        finished, timeEnd = "won", os.epoch("utc")
        local secs = math.floor((timeEnd - timeStart) / 1000)
        local key = "mines.best." .. LEVELS[level].name
        local best = tonumber(settings.get(key))
        if not best or secs < best then settings.set(key, secs) pcall(settings.save) end
    end
end

local function flag(x, y)
    if finished or state[y][x] == "open" then return end
    if state[y][x] == "flag" then state[y][x], flags = "hidden", flags - 1
    else state[y][x], flags = "flag", flags + 1 end
end

------------------------------------------------------------------ drawing
local function seconds()
    if not timeStart then return 0 end
    return math.floor(((timeEnd or os.epoch("utc")) - timeStart) / 1000)
end

local function layout()
    local w, h = t.getSize()
    form:clear()
    local L = LEVELS[level]
    local bw, bh = L.w * 2, L.h
    local bx = math.max(1, math.floor((w - bw) / 2) + 1)
    local by = 3
    -- top bar: dig/flag, mines left, time, level, new game
    form:add(ui.button({ x = 1, y = 1, text = flagMode and "Flag" or "Dig", focusable = false,
        bg = flagMode and colors.red or colors.lightGray, fg = flagMode and colors.white or colors.black,
        onClick = function() flagMode = not flagMode layout() end }))
    form:add(ui.button({ x = w - 4, y = 1, text = "New", focusable = false, onClick = function() new() layout() end }))
    form:add(ui.button({ x = w - 14, y = 1, w = 9, text = L.name, focusable = false, onClick = function()
        level = level % #LEVELS + 1
        settings.set("mines.level", level)
        pcall(settings.save)
        new()
        layout()
    end }))
    form:add({
        x = 9, y = 1, w = w - 24, h = 1, hit = function() return false end,
        draw = function(_, tt)
            tt.setCursorPos(9, 1)
            tt.setBackgroundColour(colors.white)
            local text
            if finished == "won" then
                tt.setTextColour(colors.green)
                text = "You won! " .. seconds() .. "s"
            elseif finished == "lost" then
                tt.setTextColour(colors.red)
                text = "Boom! New game?"
            else
                tt.setTextColour(colors.black)
                text = "\15" .. (L.mines - flags) .. "  " .. seconds() .. "s"
            end
            tt.write(ui.fit(text, math.max(0, w - 24)))
        end,
    })
    -- the board: 2 characters per square, a chequered green when hidden (like Google's)
    form:add({
        x = bx, y = by, w = bw, h = bh,
        hit = function(self, x, y) return x >= self.x and x < self.x + self.w and y >= self.y and y < self.y + self.h end,
        click = function(self, button, x, y)
            local cx, cy = math.floor((x - self.x) / 2) + 1, y - self.y + 1
            if button == 2 or flagMode then flag(cx, cy) else dig(cx, cy) end
        end,
        draw = function(self, tt)
            for y = 1, L.h do
                local text, fg, bg = {}, {}, {}
                for x = 1, L.w do
                    local even = (x + y) % 2 == 0
                    local s, v = state[y][x], board[y][x]
                    local ch, f, b = "  ", "f", even and "5" or "d"
                    if s == "open" then
                        b = even and "0" or "8"
                        if v > 0 then ch, f = " " .. v, colors.toBlit(NUM[v]) end
                    elseif s == "flag" then
                        ch, f = " \16", "e"
                        if finished == "lost" and v ~= -1 then ch, f = " x", "e" end
                    elseif finished == "lost" and v == -1 then
                        ch, f, b = " \15", "f", (lostAt[1] == x and lostAt[2] == y) and "e" or (even and "0" or "8")
                    end
                    text[#text + 1], fg[#fg + 1], bg[#bg + 1] = ch, f .. f, b .. b
                end
                tt.setCursorPos(self.x, self.y + y - 1)
                tt.blit(table.concat(text), table.concat(fg), table.concat(bg))
            end
        end,
    })
    local best = tonumber(settings.get("mines.best." .. L.name))
    if by + bh + 1 <= h then
        form:add(ui.label({ x = bx, y = by + bh + 1, w = bw,
            text = best and ("Best: " .. best .. "s") or "Flag: tap Dig first", fg = colors.gray }))
    end
end

-- the clock ticks along while you play
local tick = os.startTimer(1)
form.onEvent = function(ev, id)
    if ev == "timer" and id == tick then tick = os.startTimer(1) end
end
form.onResize = layout
new()
layout()
ui.run(form)
