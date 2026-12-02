-- Alt+O: change the file name the buffer will be written to.
local name = ui.save_dialog("Change Output File", ed.filename())
if not name then ui.message("") return end
buf.set_filename(buf.current(), name)
ui.message("Output file changed to " .. name)
