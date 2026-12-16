-- Solitaire (Klondike, turning one card at a time). Get every card onto the four piles
-- at the top right, ace to king in each suit.
-- Tap a card to pick it up (and the cards on top of it), then tap where it should go.
-- Tap the deck (top left) to turn a card over. Double-tap a card to send it up to the
-- piles if it can go. Built for touch screens: no dragging needed.
local ui = require("ui")
local t = term.current()
local form = ui.form(t, { bg = colors.green })

local SUITS = { "\3", "\4", "\5", "\6" } -- hearts, diamonds, clubs, spades
local RANKS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K" }
local CW = 4 -- card width
local GAP = 1

local stock, waste, found, tab, sel, moves, wonAt, lastTap

local function red(c) return c.suit <= 2 end

local function deal()
    local deck = {}
    for s = 1, 4 do for r = 1, 13 do deck[#deck + 1] = { suit = s, rank = r, up = false } end end
    for i = #deck, 2, -1 do
        local j = math.random(i)
        deck[i], deck[j] = deck[j], deck[i]
    end
    tab = {}
    for c = 1, 7 do
        tab[c] = {}
        for i = 1, c do
            local card = table.remove(deck)
            card.up = i == c
            tab[c][i] = card
        end
    end
    stock, waste, found = deck, {}, { {}, {}, {}, {} }
    sel, moves, wonAt = nil, 0, nil
end

local function top(pile) return pile[#pile] end

-- Can these cards go on that tableau column / foundation pile?
local function fitsTab(card, col)
    local under = top(tab[col])
    if not under then return card.rank == 13 end
    return under.up and red(under) ~= red(card) and under.rank == card.rank + 1
end
local function fitsFound(card, f)
    local under = top(found[f])
    if not under then return card.rank == 1 end
    return under.suit == card.suit and under.rank == card.rank - 1
end

-- The picked-up cards, and a function that takes them off where they came from.
local function picked()
    if not sel then return nil end
    if sel.from == "waste" then
        return { top(waste) }, function() table.remove(waste) end
    elseif sel.from == "found" then
        return { top(found[sel.pile]) }, function() table.remove(found[sel.pile]) end
    else
        local col, i = tab[sel.pile], sel.index
        local cards = {}
        for k = i, #col do cards[#cards + 1] = col[k] end
        return cards, function() for _ = i, #col do table.remove(col) end end
    end
end

local function flipTops()
    for c = 1, 7 do
        local card = top(tab[c])
        if card and not card.up then card.up = true end
    end
end

local function checkWin()
    for f = 1, 4 do if #found[f] < 13 then return end end
    wonAt = moves
end

local function moveTo(kind, n)
    local cards, take = picked()
    if not cards or not cards[1] then sel = nil return false end
    local ok = false
    if kind == "tab" and fitsTab(cards[1], n) then
        take()
        for _, c in ipairs(cards) do tab[n][#tab[n] + 1] = c end
        ok = true
    elseif kind == "found" and #cards == 1 and fitsFound(cards[1], n) then
        take()
        found[n][#found[n] + 1] = cards[1]
        ok = true
    end
    sel = nil
    if ok then
        moves = moves + 1
        flipTops()
        checkWin()
    end
    return ok
end

-- Double-tap: send a card up to the piles if it fits anywhere.
local function autoUp(from, pile, index)
    sel = { from = from, pile = pile, index = index }
    local cards = picked()
    if cards and #cards == 1 then
        for f = 1, 4 do
            if fitsFound(cards[1], f) then
                sel = { from = from, pile = pile, index = index }
                return moveTo("found", f)
            end
        end
    end
    sel = nil
    return false
end

local function drawCard()
    if #stock == 0 then
        -- turn the waste back over to make the deck again
        for i = #waste, 1, -1 do
            local c = table.remove(waste, i)
            c.up = false
            stock[#stock + 1] = c
        end
    else
        local c = table.remove(stock)
        c.up = true
        waste[#waste + 1] = c
    end
    sel = nil
    moves = moves + 1
end

------------------------------------------------------------------ drawing
local function cardText(c)
    local r = RANKS[c.rank]
    return (#r == 1 and (" " .. r) or r) .. SUITS[c.suit] .. " "
end

local function put(tt, x, y, text, fg, bg)
    tt.setCursorPos(x, y)
    tt.setBackgroundColour(bg)
    tt.setTextColour(fg)
    tt.write(text)
end

-- One card, face up or down; picked-up cards go light blue.
local function drawFace(tt, x, y, c, lit, rows)
    if not c.up then
        for r = 0, rows - 1 do put(tt, x, y + r, "\127\127\127\127", colors.lightBlue, colors.blue) end
        return
    end
    local bg = lit and colors.lightBlue or colors.white
    put(tt, x, y, cardText(c), red(c) and colors.red or colors.black, bg)
    for r = 1, rows - 1 do put(tt, x, y + r, "    ", colors.black, bg) end
end

local function slot(tt, x, y, label)
    put(tt, x, y, "\156\140\140\147", colors.lime, colors.green)
    put(tt, x, y + 1, label or "    ", colors.lime, colors.green)
end

local function colX(c, x0) return x0 + (c - 1) * (CW + GAP) end

local function layout()
    local w, h = t.getSize()
    form:clear()
    local x0 = math.max(1, math.floor((w - (7 * (CW + GAP) - GAP)) / 2) + 1)
    local topY, tabY = 3, 6
    form:add(ui.button({ x = 1, y = 1, text = "New game", focusable = false, onClick = function() deal() layout() end }))
    form:add({
        x = 12, y = 1, w = w - 12, h = 1, hit = function() return false end,
        draw = function(_, tt)
            local text = wonAt and ("You won in " .. wonAt .. " moves!") or (moves .. " moves")
            put(tt, 12, 1, ui.fit(text, w - 12), wonAt and colors.yellow or colors.white, colors.green)
        end,
    })
    local board = {
        x = 1, y = 2, w = w, h = h - 1,
        hit = function(_, _, y) return y >= 2 end,
    }
    function board.draw(_, tt)
        -- deck, turned card, then the four piles
        if #stock > 0 then drawFace(tt, colX(1, x0), topY, { up = false }, false, 2)
        else slot(tt, colX(1, x0), topY, " \24  ") end
        local wc = top(waste)
        if wc then drawFace(tt, colX(2, x0), topY, wc, sel and sel.from == "waste", 2)
        else slot(tt, colX(2, x0), topY) end
        for f = 1, 4 do
            local fc = top(found[f])
            if fc then drawFace(tt, colX(3 + f, x0), topY, fc, sel and sel.from == "found" and sel.pile == f, 2)
            else slot(tt, colX(3 + f, x0), topY, " " .. SUITS[f] .. "  ") end
        end
        -- the seven columns: each card shows one row, the last shows two. If a column
        -- won't fit, its face-down cards squash into one row.
        local room = h - tabY
        for c = 1, 7 do
            local col, x = tab[c], colX(c, x0)
            if #col == 0 then slot(tt, x, tabY, " K  ")
            else
                local down = 0
                for _, card in ipairs(col) do if not card.up then down = down + 1 end end
                local squash = #col + 1 > room and down > 1
                local y = tabY
                for i, card in ipairs(col) do
                    if squash and not card.up and i > 1 then
                        -- skip: shown together on the first row
                    else
                        local last = i == #col
                        local lit = sel and sel.from == "tab" and sel.pile == c and i >= sel.index
                        if squash and not card.up then
                            put(tt, x, y, ("\127%d\127\127"):format(math.min(9, down)), colors.lightBlue, colors.blue)
                        else
                            drawFace(tt, x, y, card, lit, last and 2 or 1)
                        end
                        card.drawY = y
                        y = y + 1
                    end
                end
            end
        end
    end
    function board.click(_, _, x, y)
        -- which thing was tapped?
        local c = math.floor((x - x0) / (CW + GAP)) + 1
        if c < 1 or c > 7 or x - colX(c, x0) >= CW then sel = nil return end
        local now = os.epoch("utc")
        local double = lastTap and lastTap.c == c and lastTap.y == y and now - lastTap.at < 500
        lastTap = { c = c, y = y, at = now }
        if y >= topY and y <= topY + 1 then
            if c == 1 then drawCard() return end
            if c == 2 then
                if not top(waste) then return end
                if double then autoUp("waste") return end
                if sel and sel.from == "waste" then sel = nil else sel = { from = "waste" } end
                return
            end
            if c >= 4 then
                local f = c - 3
                if sel then moveTo("found", f) return end
                if top(found[f]) then sel = { from = "found", pile = f } end
            end
            return
        end
        if y < tabY then sel = nil return end
        local col = tab[c]
        -- the card at that row (the last card covers two rows)
        local idx
        for i, card in ipairs(col) do
            if card.drawY and y >= card.drawY then idx = i end
        end
        if sel and not (sel.from == "tab" and sel.pile == c) then moveTo("tab", c) return end
        if not idx then sel = nil return end
        local card = col[idx]
        if not card.up then
            if idx == #col then card.up = true moves = moves + 1 end
            sel = nil
            return
        end
        if double and idx == #col then autoUp("tab", c, idx) return end
        if sel and sel.from == "tab" and sel.pile == c and sel.index == idx then sel = nil return end
        sel = { from = "tab", pile = c, index = idx }
    end
    form:add(board)
end

form.onResize = layout
deal()
layout()
ui.run(form)
