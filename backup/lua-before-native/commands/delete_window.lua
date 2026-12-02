-- F4: delete the window next to this one (this window grows over it).
local brief = require "brief"
local dir = brief.get_direction("Select window edge to delete (use cursor keys).")
if not dir then return end
local ok, msg = win.delete(dir)
if not ok then ui.error(msg) end
