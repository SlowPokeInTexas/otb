-- Alt+R: insert the contents of a file (chosen in the file dialog) at the cursor.
local name = ui.open_dialog("Read File into Buffer")
if not name then ui.message("") return end
local f, err = io.open(name, "rb")
if not f then ui.error(err) return end
-- a huge file would have to be loaded whole into the window: open it instead
local size = f:seek("end")
if size > app.option("large_window_mb") * 1024 * 1024 then
  f:close()
  ui.error("File too large to read into the buffer; use Alt+E to edit it.")
  return
end
f:seek("set")
local text = f:read("a"):gsub("\r\n", "\n")
f:close()
ed.insert(text)
ui.message("File read.")
