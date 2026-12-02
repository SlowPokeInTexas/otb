-- Shift+F5: repeat the last search in the same direction.
local brief = require "brief"
local s = brief.search
if not s.pattern then ui.error("No previous search.") return end
brief.find(s.pattern, s.backward, true)
