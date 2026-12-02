-- Alt+W: write the buffer, or the marked block to a file chosen in the file dialog.
local brief = require "brief"
if ed.has_selection() then
  local name = ui.save_dialog("Write Marked Block")
  if not name then ui.message("") return end
  local text = ed.selection()
  local f, err = io.open(name, "wb")
  if not f then ui.error(err) return end
  f:write(text)
  f:close()
  ed.mark(nil)
  ui.message("Block written to " .. name)
else
  brief.save_buffer(buf.current())
end
