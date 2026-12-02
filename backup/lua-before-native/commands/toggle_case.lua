-- Ctrl+F5: toggle case sensitive searching.
local s = require("brief").search
s.case = not s.case
ui.message(s.case and "Case sensitive search." or "Case insensitive search.")
