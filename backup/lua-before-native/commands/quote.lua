-- Alt+Q: insert the next key literally (Ctrl+letter gives a control character).
local key = ui.getkey("Quote: ")
local brief = require "brief"
local text
local ctrl = key:match("^Ctrl%+(%a)$")
if ctrl then
  text = string.char(ctrl:upper():byte() - 64)
elseif key == "Enter" then text = "\r"
elseif key == "Esc" then text = "\27"
else text = brief.key_to_text(key) end
ui.message("")
if text then ed.insert(text) else ui.beep() end
