-- Alt+E: edit a file, chosen in the system file dialog.
-- The file does not have to exist: a new name creates a new buffer that is
-- written on the first Alt+W.
local name = ui.open_dialog("Edit File", nil, false)
if not name then ui.message("") return end
local ok, id = pcall(buf.open, name)
if not ok then ui.error(tostring(id)) return end
buf.show(id)
local b = buf.info(id)
ui.message(string.format("%s: %d line%s", b.file, b.lines, b.lines == 1 and "" or "s"))
