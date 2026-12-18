-- Lua in colour, with line numbers down the side: used by Editor and Text Viewer.
--   local codeview = require("codeview")
--   codeview.attach(area, function() return isLuaFile end)   -- area: a ui.textarea
local M = {}

local KEYWORDS = {}
for w in ("and break do else elseif end for function goto if in local not or repeat return then until while")
    :gmatch("%S+") do KEYWORDS[w] = true end
local VALUES = { ["true"] = true, ["false"] = true, ["nil"] = true }
local C = {
    keyword = colors.blue, value = colors.purple, string = colors.green, comment = colors.gray,
    number = colors.magenta, text = colors.black,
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
            add(word, KEYWORDS[word] and C.keyword or VALUES[word] and C.value or C.text)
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
        local state
        for i = 1, self.sy do _, state = M.lexLine(self.lines[i], state) end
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
