-- Alt+N: show the next buffer in this window.
local brief = require "brief"
local list = buf.list()
if #list < 2 then ui.message("No other buffers.") return end
local i = brief.buffer_index(list, buf.current())
brief.show_buffer(list[i % #list + 1].id)
