-- Alt+0..Alt+9: drop the bookmark named by the digit of the key pressed.
-- When run another way (e.g. from F10) it asks for the number.
local brief = require "brief"
local n = app.last_key():match("^Alt%+(%d)$")
if not n then
  local key = ui.getkey("Drop bookmark [0-9]: ")
  n = key:match("^(%d)$")
  if not n then ui.message("") return end
end
local line, col = ed.pos()
brief.bookmarks[n] = { buf = buf.current(), line = line, col = col }
ui.message("Bookmark dropped.")
