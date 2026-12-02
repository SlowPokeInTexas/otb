-- Ctrl+R: repeat the next key (command or character) a number of times.
local brief = require "brief"
local s = ui.prompt("Repeat count: ", "")
local n = tonumber(s or "")
if not n or n < 1 then ui.message("") return end
local key = ui.getkey("Press the key to repeat " .. n .. " times...")
ui.message("")
if app.binding(key) then
  for _ = 1, n do
    if not app.run_key(key) then break end
  end
else
  local text = brief.key_to_text(key)
  if text then ed.insert(string.rep(text, n)) else ui.beep() end
end
