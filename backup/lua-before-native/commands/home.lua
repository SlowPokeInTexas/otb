-- Brief Home: once = start of line, twice = top of window, three times = top of buffer.
local n = app.consecutive()
local line = ed.pos()
if n == 1 then
  ed.move_to(line, 1)
elseif n == 2 then
  ed.move_to(ed.top_line(), 1)
else
  ed.move_to(1, 1)
end
