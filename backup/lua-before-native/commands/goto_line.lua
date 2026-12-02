-- Alt+G: go to a line number.
local s = ui.prompt("Go to line: ")
if not s or s == "" then ui.message("") return end
local n = tonumber(s)
if not n then ui.error("Invalid line number.") return end
ed.move_to(math.floor(n), 1)
ui.message("")
