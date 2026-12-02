-- F1: move to the window in the direction of the next cursor key.
local brief = require "brief"
local dir = brief.get_direction("Point to destination (use cursor keys).")
if dir and not win.focus(dir) then ui.error("No window there.") end
