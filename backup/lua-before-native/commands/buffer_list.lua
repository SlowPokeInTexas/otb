-- Alt+B: pick a buffer from a list.
local brief = require "brief"
local list = buf.list()
local items, cur = {}, brief.buffer_index(list, buf.current())
for i, b in ipairs(list) do
  items[i] = string.format("%s %-50s %6d lines", b.modified and "*" or " ", b.name, b.lines)
end
local i = ui.choose("Buffer List", items, cur)
if i then brief.show_buffer(list[i].id) end
