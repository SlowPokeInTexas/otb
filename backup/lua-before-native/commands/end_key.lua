-- Brief End: once = end of line, twice = end of window, three times = end of buffer.
local n = app.consecutive()
if n == 2 then
  local last = math.min(ed.top_line() + ed.window_lines() - 1, ed.line_count())
  ed.move_to(last)
elseif n >= 3 then
  ed.move_to(ed.line_count())
end
ed.cmd("LineEnd")
