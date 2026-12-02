-- Ctrl+End: last line in the window, same column.
local _, col = ed.pos()
ed.move_to(math.min(ed.top_line() + ed.window_lines() - 1, ed.line_count()), col)
