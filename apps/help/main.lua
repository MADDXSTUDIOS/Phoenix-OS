-- Help: the Phoenix OS help pages live on the Phoenix Software website, so this opens
-- them in Firebird. Without Firebird, it says so and offers the Ember Store.
local ui = require("ui")
local URL = "https://phoenixsoftwaremx.github.io/phoenix/help/"

-- Firebird's app id is "firebird" (from the Ember Store); launching fails without it
if phoenix.launch("firebird", URL) then return end

term.setBackgroundColor(colors.white)
term.clear()
local pick = ui.message(term.current(), "Help",
    "Phoenix OS help opens in the Firebird web browser, which isn't installed. Get it free from the Ember Store.",
    { "Ember Store", "Close" })
if pick == 1 then phoenix.launch("store", "firebird") end
