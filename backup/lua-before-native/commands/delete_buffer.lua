-- Ctrl+-: delete the current buffer.
local brief = require "brief"
local id = buf.current()
local b = buf.info(id)
if b.modified then
  local a = brief.ask("This buffer has not been saved. Delete [ynw]? ", "ynw")
  if a == "w" then
    if not brief.save_buffer(id) then return end
  elseif a ~= "y" then
    ui.message("")
    return
  end
end
buf.close(id)
ui.message("Buffer deleted.")
