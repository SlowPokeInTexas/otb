-- Ctrl+C: scroll so the current line is in the middle of the window.
local line = ed.pos()
ed.set_top_line(math.max(1, line - ed.window_lines() // 2))
