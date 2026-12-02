-- Shift+Tab: outdents the marked block, otherwise moves to the previous tab stop.
if ed.has_selection() then
  ed.cmd("BlockUnindent")
else
  local line, col = ed.pos()
  local tw = ed.tab_width()
  ed.move_to(line, math.max(1, ((col - 2) // tw) * tw + 1))
end
