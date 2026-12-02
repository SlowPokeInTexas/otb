-- Cursor left. Stops at column 1 (Brief does not wrap to the previous line).
local _, col = ed.pos()
if col > 1 then ed.cmd("Left") end
