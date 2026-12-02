-- F3: split the current window; the cursor key gives the side of the new one.
local brief = require "brief"
local dir = brief.get_direction("Select side for new window (use cursor keys).")
if not dir then return end
local ok, msg = win.split(dir)
if not ok then ui.error(msg) end
