-- Editor: create and edit text files, and Lua code.
-- File menu: New, Open, Save, Save As, Close. Ctrl+N / Ctrl+O / Ctrl+S work too.
-- Lua files get code mode: colours, line numbers, smarter indenting and Run (F5).
local ui = require("ui")
local t = term.current()
local form = ui.form(t)
local path = ... -- the file being edited, or nil for a new, unsaved one
local dirty = false
local area, status, bar, gutter
local run, layout
local code = false -- code mode: colours, line numbers, indenting help, Run

------------------------------------------------------------------ Lua colours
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
local function lexLine(line, state)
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

local function name() return path and fs.getName(path) or "Untitled" end

-- Phoenix's own files: editing them can break the system, and updates or Repair put them back.
local function isSystem(p)
    return p ~= nil and (p == "/startup.lua" or p:match("^/startup/") or p:match("^/system/")
        or p:match("^/lib/") or p:match("^/apps/")) ~= nil
end

local function refreshTitle()
    phoenix.window.setTitle((dirty and "*" or "") .. name() .. " - Editor")
end

local function setPath(p)
    path = p and ("/" .. fs.combine(p, "")) or nil
    code = path ~= nil and path:lower():match("%.lua$") ~= nil
end

local function load(p)
    local f = fs.open(p, "r")
    if not f then return false, "Couldn't open " .. p end
    area:setText(f.readAll() or "")
    f.close()
    return true
end

-- Ask where to save, with the Save box (it asks before replacing a file).
local function askPath(title)
    return ui.fileDialog(t, {
        mode = "save", title = title, remember = "editor",
        name = path and fs.getName(path) or (name() .. ".txt"),
        dir = path and ("/" .. fs.getDir(path)) or nil,
    })
end

local function save(as)
    local p = path
    if as or not p then
        p = askPath(as and "Save as" or "Save")
        if not p then return false end
    end
    local f, err = fs.open(p, "w")
    if not f then
        ui.message(t, "Save", err or ("Couldn't save " .. p))
        return false
    end
    f.write(area:getText())
    f.close()
    local was = code
    setPath(p)
    dirty = false
    refreshTitle()
    if code ~= was then layout() end
    return true
end

-- Before throwing work away: true means go ahead.
local function okToDiscard()
    if not dirty then return true end
    local a = ui.message(t, "Editor", "Save changes to " .. name() .. "?", { "Save", "Don't save", "Cancel" })
    if a == 1 then return save(false) end
    return a == 2
end

local function new()
    if not okToDiscard() then return end
    area:setText("")
    setPath(nil)
    dirty = false
    refreshTitle()
end

local function open()
    if not okToDiscard() then return end
    local p = ui.fileDialog(t, { mode = "open", title = "Open", remember = "editor",
        dir = path and ("/" .. fs.getDir(path)) or nil })
    if not p then return end
    local ok, err = load(p)
    if not ok then ui.message(t, "Open", err) return end
    setPath(p)
    dirty = false
    refreshTitle()
end

-- Run what's being written (saved first) in its own window.
run = function()
    if dirty or not path then
        if not save(false) then return end
    end
    local ok, err = phoenix.run(path)
    if not ok and err then ui.message(t, "Run", tostring(err)) end
end

local function close()
    if okToDiscard() then form.done = true end
end

layout = function()
    local w, h = t.getSize()
    local keep = area
    form:clear()
    area = form:add(ui.textarea({ x = 1, y = 2, w = w, h = h - 2, onChange = function()
        if not dirty then dirty = true refreshTitle() end
    end }))
    if keep then area.lines, area.cx, area.cy, area.sx, area.sy = keep.lines, keep.cx, keep.cy, keep.sx, keep.sy end
    -- code mode: room on the left for line numbers, and Lua in colour
    local plainDraw = area.draw
    function area:draw(tt, f)
        local gw = code and (#tostring(#self.lines) + 2) or 0
        self.x, self.w = 1 + gw, w - gw
        if not code then return plainDraw(self, tt, f) end
        self:fix()
        -- carry long comments and strings down from the top of the file
        local state
        for i = 1, self.sy do _, state = lexLine(self.lines[i], state) end
        for r = 1, self.h do
            local n = self.sy + r
            local line = self.lines[n]
            tt.setCursorPos(1, self.y + r - 1)
            tt.setBackgroundColour(colors.lightGray)
            tt.setTextColour(n == self.cy and colors.black or colors.gray)
            tt.write(line and (" " .. ("%" .. (gw - 2) .. "d"):format(n) .. " ") or (" "):rep(gw))
            tt.setBackgroundColour(colors.white)
            local parts
            if line then parts, state = lexLine(line, state) else parts = {} end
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
    -- smarter indenting for code: one step in after "then", "do", "function"... and
    -- back out when a line becomes "end", "else" or "until"
    local plainKey, plainChar = area.key, area.char
    function area:key(k)
        if code and k == keys.enter and not self.readonly then
            local line = self.lines[self.cy]
            local before = line:sub(1, self.cx - 1):gsub("%-%-.*$", "")
            local indent = line:match("^%s*")
            local opens = before:match("%f[%w]then%s*$") or before:match("%f[%w]do%s*$") or before:match("%f[%w]else%s*$")
                or before:match("%f[%w]repeat%s*$") or before:match("function%s*[%w_.:]*%s*%b()%s*$")
                or before:match("[{(]%s*$")
            self:insert("\n" .. indent .. (opens and "    " or ""))
            self:fix()
            return true
        end
        return plainKey(self, k)
    end
    function area:char(c)
        plainChar(self, c)
        if not code then return end
        local line = self.lines[self.cy]
        local indent, word = line:match("^(%s*)(%S+)$")
        if indent and #indent >= 4 and self.cx == #line + 1
            and (word == "end" or word == "else" or word == "elseif" or word == "until" or word == "}") then
            -- only once: when it's still at the same depth as the line above
            local prev
            for i = self.cy - 1, 1, -1 do
                if self.lines[i]:find("%S") then prev = self.lines[i]:match("^%s*") break end
            end
            if prev and #indent >= #prev then
                self.lines[self.cy] = line:sub(5)
                self.cx = self.cx - 4
            end
        end
    end
    status = form:add({
        x = 1, y = h, w = w, h = 1, hit = function() return false end,
        draw = function(self, tt)
            local pos = (code and "Lua  " or "") .. ("Ln %d, Col %d"):format(area.cy, area.cx)
            local left = " " .. (path or "Untitled (not saved yet)") .. (dirty and "  (unsaved)" or "")
            local warn = isSystem(path)
            if warn then left = " System file: edits can break Phoenix OS, and updates may undo them" end
            tt.setCursorPos(1, h)
            tt.setBackgroundColor(warn and colors.orange or colors.lightGray)
            tt.setTextColor(warn and colors.white or colors.gray)
            tt.write(ui.fit(left:sub(1, w - #pos - 2), w - #pos - 1) .. pos .. " ")
        end,
    })
    bar = form:add(ui.menubar({ x = 1, y = 1, w = w, menus = {
        { "File", {
            { "New", new, key = "Ctrl+N" },
            { "Open...", open, key = "Ctrl+O" },
            { "Save", function() save(false) end, key = "Ctrl+S" },
            { "Save as...", function() save(true) end },
            { "-" },
            { "Close", close },
        } },
        { "Code", {
            { "Run", run, key = "F5" },
            { "-" },
            { code and "Code colours: on" or "Code colours: off", function() code = not code layout() end },
        } },
    } }))
    form:setFocus(area)
end

form.onKey = function(k)
    if k == keys.f5 then run() return true end
end
form.onShortcut = function(k)
    if k == keys.s then save(false) return true end
    if k == keys.o then open() return true end
    if k == keys.n then new() return true end
end
form.onResize = layout

layout()
if path then
    if not path:match("^/") then path = shell.resolve(path) end
    setPath(path)
    if fs.exists(path) and not fs.isDir(path) then
        local ok, err = load(path)
        if not ok then ui.message(t, "Editor", err) end
    end
    -- a path that doesn't exist yet is a new file that will be saved there
end
refreshTitle()
layout() -- menus match the mode the file opened in
ui.run(form)
