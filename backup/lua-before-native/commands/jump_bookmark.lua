-- Alt+J: jump to a bookmark.
local brief = require "brief"
local key = ui.getkey("Go to bookmark [0-9]: ")
local n = key:match("^(%d)$")
if not n then ui.message("") return end
local b = brief.bookmarks[n]
if not b then ui.error("That bookmark does not exist.") return end
local ok = pcall(buf.show, b.buf)
if not ok then ui.error("The bookmark's buffer has been deleted.") return end
ed.move_to(b.line, b.col)
ui.message("")
