-- Ctrl+D: scroll the text one line, the cursor stays on its line if it can.
local top, rows, count = ed.top_line(), ed.window_lines(), ed.line_count()
if top + rows - 1 >= count then return end
ed.set_top_line(top + 1)
local line, col = ed.pos()
if line < top + 1 then ed.move_to(top + 1, col) end
