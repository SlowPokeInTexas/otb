-- Show the full text (with traceback) of the last script error.
local err = app.last_error()
if err == "" then ui.message("No errors.") return end
local lines = {}
for l in (err .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l end
ui.choose("Last script error", lines)
