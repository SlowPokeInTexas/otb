-- Enter: split the line (insert mode) or move to the next line (overstrike).
if ed.insert_mode() then
  ed.cmd("LineBreak")
else
  local line = ed.pos()
  if line >= ed.line_count() then
    ed.move_to(line)
    ed.cmd("LineEnd")
    ed.cmd("LineBreak")
  else
    ed.move_to(line + 1, 1)
  end
end
