-- Backspace: delete the character before the cursor (joins lines at column 1).
local line, col = ed.pos()
local text = ed.line(line) or ""
-- in virtual space just move left
if col > 1 and ed.text(line, col - 1, line, col) == "" and col - 1 > #text then
  ed.move_to(line, col - 1)
else
  ed.cmd("DeleteLastChar")
end
