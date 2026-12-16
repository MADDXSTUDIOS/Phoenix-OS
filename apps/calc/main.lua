-- Calculator: tap the buttons or type. Enter or = works it out, Backspace rubs out
-- the last digit, Delete or Esc clears.
local ui = require("ui")
local t = term.current()
local form = ui.form(t)

local cur = "0"      -- what's on the display
local acc = nil      -- the number waiting for the next one
local op = nil       -- "+", "-", "*" or "/"
local fresh = true   -- the next digit starts a new number
local err = nil      -- "Can't divide by 0" and friends
local MAXLEN = 14

local SYMBOL = { ["+"] = "+", ["-"] = "-", ["*"] = "\215", ["/"] = "\247" }

local function show(n)
    if n ~= n or n == math.huge or n == -math.huge then return nil end
    if n == math.floor(n) and math.abs(n) < 1e15 then return ("%d"):format(n) end
    local s = ("%.10g"):format(n)
    if s:find("e") then return s end
    s = s:gsub("(%..-)0+$", "%1"):gsub("%.$", "")
    return s
end

local function value() return tonumber(cur) or 0 end

local function work(a, o, b)
    if o == "+" then return a + b end
    if o == "-" then return a - b end
    if o == "*" then return a * b end
    if o == "/" then
        if b == 0 then return nil, "Can't divide by 0" end
        return a / b
    end
    return b
end

local function clear()
    cur, acc, op, fresh, err = "0", nil, nil, true, nil
end

local function finish()
    if op and acc then
        local r, e = work(acc, op, value())
        local s = r and show(r)
        if not s then
            clear()
            err = e or "Too big"
            return false
        end
        cur = s
    end
    acc, op, fresh = nil, nil, true
    return true
end

local function press(k)
    if err then clear() end
    if k:match("^%d$") then
        if fresh or cur == "0" then cur = k else
            if #cur < MAXLEN then cur = cur .. k end
        end
        fresh = false
    elseif k == "." then
        if fresh then cur = "0." elseif not cur:find(".", 1, true) and #cur < MAXLEN then cur = cur .. "." end
        fresh = false
    elseif SYMBOL[k] then
        if op and not fresh then
            if not finish() then return end
        end
        acc, op, fresh = value(), k, true
    elseif k == "=" then
        finish()
    elseif k == "C" then
        clear()
    elseif k == "back" then
        if not fresh then
            cur = cur:sub(1, -2)
            if cur == "" or cur == "-" then cur, fresh = "0", true end
        end
    elseif k == "neg" then
        if cur ~= "0" then cur = cur:sub(1, 1) == "-" and cur:sub(2) or ("-" .. cur) end
    elseif k == "%" then
        local v = value() / 100
        if acc and (op == "+" or op == "-") then v = acc * v end
        cur, fresh = show(v) or "0", true
    end
end

------------------------------------------------------------------ layout
local KEYS = {
    { { "C", "C" }, { "\171", "back" }, { "%", "%" }, { "\247", "/" } },
    { { "7", "7" }, { "8", "8" }, { "9", "9" }, { "\215", "*" } },
    { { "4", "4" }, { "5", "5" }, { "6", "6" }, { "-", "-" } },
    { { "1", "1" }, { "2", "2" }, { "3", "3" }, { "+", "+" } },
    { { "\177", "neg" }, { "0", "0" }, { ".", "." }, { "=", "=" } },
}

local function layout()
    local w, h = t.getSize()
    form:clear()
    local bw = math.max(3, math.floor((w - 5) / 4))
    local gridW = bw * 4 + 3
    local x0 = math.floor((w - gridW) / 2) + 1
    -- buttons get 1 row each, with a gap row when there's room
    local gap = h >= 15 and 1 or 0
    local y0 = h - (#KEYS * (1 + gap) - gap)
    -- the display: the sum so far on top, the number underneath
    form:add({
        x = x0, y = 1, w = gridW, h = y0 - 1, hit = function() return false end,
        draw = function(self, tt)
            tt.setBackgroundColour(colors.lightGray)
            for y = 2, y0 - 2 do
                tt.setCursorPos(x0, y)
                tt.write((" "):rep(gridW))
            end
            local top = acc and (show(acc) .. " " .. SYMBOL[op]) or ""
            tt.setTextColour(colors.gray)
            tt.setCursorPos(x0 + gridW - #top - 1, 2)
            tt.write(top)
            local big = err or cur
            if #big > gridW - 2 then big = big:sub(1, gridW - 2) end
            tt.setTextColour(err and colors.red or colors.black)
            tt.setCursorPos(x0 + gridW - #big - 1, math.max(3, y0 - 2))
            tt.write(big)
        end,
    })
    for r, row in ipairs(KEYS) do
        for c, k in ipairs(row) do
            local isOp = SYMBOL[k[2]] ~= nil
            local isEq = k[2] == "="
            form:add(ui.button({
                x = x0 + (c - 1) * (bw + 1), y = y0 + (r - 1) * (1 + gap), w = bw, text = k[1], focusable = false,
                bg = isEq and colors.orange or (isOp and colors.blue or colors.lightGray),
                fg = (isEq or isOp) and colors.white or colors.black,
                onClick = function() press(k[2]) end,
            }))
        end
    end
end

-- typing: digits and + - * / . = work straight away
form.onEvent = function(ev, a)
    if ev == "char" then
        if a:match("^[%d%.%+%-%*/%%=]$") then press(a)
        elseif a == "x" or a == "X" then press("*")
        elseif a == "c" or a == "C" then press("C") end
    end
end
form.onKey = function(k)
    if k == keys.enter or k == keys.numPadEnter then press("=") return true end
    if k == keys.backspace then press("back") return true end
    if k == keys.delete or k == keys.escape then press("C") return true end
end
form.onResize = layout

layout()
ui.run(form)
