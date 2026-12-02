-- Shift+Ins: insert the system clipboard at the cursor.
local text = app.clipboard()
if not text or text == "" then ui.error("Clipboard is empty.") return end
ed.mark(nil)
ed.insert(text)
ui.message("Clipboard inserted.")
