-- Ctrl+Home: first line in the window, same column.
local _, col = ed.pos()
ed.move_to(ed.top_line(), col)
