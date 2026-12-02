-- Ctrl+B: scroll so the current line is at the bottom of the window.
local line = ed.pos()
ed.set_top_line(math.max(1, line - ed.window_lines() + 1))
