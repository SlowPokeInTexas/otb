-- F2: pick an edge, then move it with the cursor keys; Enter or Esc ends.
local brief = require "brief"
local edge = brief.get_direction("Select an edge to move (use cursor keys).")
if not edge then return end
local stacked = (edge == "up" or edge == "down")
while true do
  local key = ui.getkey("Move to new edge position and press Enter.")
  if key == "Enter" or key == "Esc" then break end
  local delta = 0
  if stacked then
    if key == "Up" then delta = -1 elseif key == "Down" then delta = 1 end
  else
    if key == "Left" then delta = -1 elseif key == "Right" then delta = 1 end
  end
  if delta == 0 then
    ui.beep()
  elseif not win.move_edge(edge, delta) then
    ui.error("That edge cannot be moved.")
    return
  end
end
ui.message("")
