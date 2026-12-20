-- Lua in colour, with line numbers down the side: used by Editor and Text Viewer.
--   local codeview = require("codeview")
--   codeview.attach(area, function() return isLuaFile end)   -- area: a ui.textarea
local M = {}

-- Colours, roughly like VS Code's light theme (on Phoenix's white editor):
--   if/then/end, for, return...    purple     local, function     blue
--   true, false, nil               orange     numbers             red
--   "strings"                      green      -- comments         grey
--   print, fs, term, phoenix...    cyan       name(  (a call)     brown
local CONTROL, DECLARE = {}, {}
for w in ("and break do else elseif end for goto if in not or repeat return then until while"):gmatch("%S+") do CONTROL[w] = true end
for w in ("local function"):gmatch("%S+") do DECLARE[w] = true end
local VALUES = { ["true"] = true, ["false"] = true, ["nil"] = true }
-- Lua's and CraftOS's built-in globals, plus Phoenix's own
local BUILTIN = {}
for w in ([[_G _ENV assert error getmetatable ipairs load loadstring next pairs pcall print rawequal
    rawget rawlen rawset require select setmetatable tonumber tostring type xpcall unpack dofile loadfile
    sleep write read printError
    string table math coroutine os io bit32 utf8 debug
    fs term colors colours keys shell multishell peripheral redstone rs http textutils parallel window
    paintutils settings vector gps rednet disk turtle pocket commands help textutils
    phoenix ui]]):gmatch("%S+") do BUILTIN[w] = true end
local C = {
    control = colors.purple, declare = colors.blue, value = colors.orange, string = colors.green,
    comment = colors.gray, number = colors.red, builtin = colors.cyan, call = colors.brown, text = colors.black,
}

-- One line of Lua to { { text, colour }, ... }. `state` carries a long comment or
-- string ([[ ... ]]) over from the line before; returns the state for the next line.
function M.lexLine(line, state)
    local out, i, n = {}, 1, #line
    local function add(text, col)
        if text == "" then return end
        local last = out[#out]
        if last and last[2] == col then last[1] = last[1] .. text else out[#out + 1] = { text, col } end
    end
    local function long(kind, eq)
        local close = "]" .. eq .. "]"
        local e = line:find(close, i, true)
        local col = kind == "comment" and C.comment or C.string
        if e then
            add(line:sub(i, e + #close - 1), col)
            i = e + #close
            return nil
        end
        add(line:sub(i), col)
        i = n + 1
        return { kind = kind, eq = eq }
    end
    if state then state = long(state.kind, state.eq) end
    while i <= n and not state do
        local c = line:sub(i, i)
        if line:sub(i, i + 1) == "--" then
            local eq = line:match("^%-%-%[(=*)%[", i)
            if eq then
                add(line:sub(i, i + 3 + #eq), C.comment)
                i = i + 4 + #eq
                state = long("comment", eq)
            else
                add(line:sub(i), C.comment)
                i = n + 1
            end
        elseif c == "[" and line:match("^%[=*%[", i) then
            local eq = line:match("^%[(=*)%[", i)
            add(line:sub(i, i + 1 + #eq), C.string)
            i = i + 2 + #eq
            state = long("string", eq)
        elseif c == '"' or c == "'" then
            local j = i + 1
            while j <= n do
                local d = line:sub(j, j)
                if d == "\\" then j = j + 2
                elseif d == c then break
                else j = j + 1 end
            end
            add(line:sub(i, j), C.string)
            i = j + 1
        elseif c:match("%d") or (c == "." and line:sub(i + 1, i + 1):match("%d")) then
            local num = line:match("^0[xX]%x+", i) or line:match("^%d*%.?%d+[eE][%+%-]?%d+", i)
                or line:match("^%d*%.?%d*", i)
            add(num, C.number)
            i = i + #num
        elseif c:match("[%a_]") then
            local word = line:match("^[%w_]+", i)
            local before = line:sub(i - 1, i - 1)
            local after = line:match("^%s*(.)", i + #word)
            local col
            if CONTROL[word] then col = C.control
            elseif DECLARE[word] then col = C.declare
            elseif VALUES[word] then col = C.value
            elseif BUILTIN[word] and before ~= "." and before ~= ":" then col = C.builtin
            elseif after == "(" or after == "{" or after == '"' or after == "'" then col = C.call
            else col = C.text end
            add(word, col)
            i = i + #word
        else
            add(c, C.text)
            i = i + 1
        end
    end
    return out, state
end


-- Draw the text area as code (when isCode() says so): line numbers on a grey strip
-- on the left, the line with the cursor picked out, and Lua in colour.
function M.attach(area, isCode)
    local plainDraw = area.draw
    local baseX, baseW = area.x, area.w
    function area:draw(tt, f)
        local code = isCode()
        local gw = code and (#tostring(#self.lines) + 2) or 0
        self.x, self.w = baseX + gw, baseW - gw
        if not code then return plainDraw(self, tt, f) end
        self:fix()
        -- carry long comments and strings down from the top of the file
        -- What's open at the top of the screen (a long string or comment carried on
        -- from above). Each line's result is remembered, so typing in a big file
        -- doesn't mean colouring every line above the screen again on every key.
        local cache = self.lexCache or {}
        self.lexCache = cache
        local state
        for i = 1, self.sy do
            local line, c = self.lines[i], cache[i]
            local same = c and c.line == line and (c.inState == state or (c.inState and state
                and c.inState.kind == state.kind and c.inState.eq == state.eq))
            if same then
                state = c.outState
            else
                local _, out = M.lexLine(line, state)
                cache[i] = { line = line, inState = state, outState = out }
                state = out
            end
        end
        for r = 1, self.h do
            local n = self.sy + r
            local line = self.lines[n]
            tt.setCursorPos(baseX, self.y + r - 1)
            tt.setBackgroundColour(colors.lightGray)
            tt.setTextColour((n == self.cy and not self.readonly) and colors.black or colors.gray)
            tt.write(line and (" " .. ("%" .. (gw - 2) .. "d"):format(n) .. " ") or (" "):rep(gw))
            tt.setBackgroundColour(colors.white)
            local parts
            if line then parts, state = M.lexLine(line, state) else parts = {} end
            -- what fits, from the horizontal scroll position
            local skip, room = self.sx, self.w
            for _, part in ipairs(parts) do
                local text = part[1]
                if skip >= #text then skip = skip - #text
                else
                    text = text:sub(skip + 1, skip + room)
                    skip = 0
                    tt.setTextColour(part[2])
                    tt.write(text)
                    room = room - #text
                    if room <= 0 then break end
                end
            end
            if room > 0 then tt.write((" "):rep(room)) end
        end
    end
end

return M
