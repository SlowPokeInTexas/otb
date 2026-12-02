-- Alt+D: delete the current line.
local _, col = ed.pos()
ed.cmd("DeleteLine")
local line = ed.pos()
ed.move_to(line, col)
