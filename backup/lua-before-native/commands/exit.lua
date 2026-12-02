-- Alt+X: exit, asking about modified buffers.
local brief = require "brief"
local mod = brief.modified_buffers()
if #mod > 0 then
  local a = brief.ask(#mod .. " buffer" .. (#mod == 1 and " has" or "s have") ..
    " not been saved. Exit [ynw]? ", "ynw")
  if a == "w" then
    for _, b in ipairs(mod) do
      if not brief.save_buffer(b.id) then return end
    end
  elseif a ~= "y" then
    ui.message("")
    return
  end
end
app.exit()
