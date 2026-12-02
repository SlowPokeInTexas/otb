-- Ctrl+E: scroll the text one line the other way.
local top, rows = ed.top_line(), ed.window_lines()
if top <= 1 then return end
ed.set_top_line(top - 1)
local line, col = ed.pos()
local last = top - 1 + rows - 1
if line > last then ed.move_to(last, col) end
