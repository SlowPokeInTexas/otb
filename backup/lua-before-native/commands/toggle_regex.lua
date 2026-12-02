-- Ctrl+F6: toggle regular expressions in search and translate.
local s = require("brief").search
s.regex = not s.regex
ui.message(s.regex and "Regular expressions on." or "Regular expressions off.")
