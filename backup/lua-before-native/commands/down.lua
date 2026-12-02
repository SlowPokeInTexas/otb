-- Cursor down one line, keeping the column.
local line = ed.pos()
if line < ed.line_count() then ed.cmd("Down") end
