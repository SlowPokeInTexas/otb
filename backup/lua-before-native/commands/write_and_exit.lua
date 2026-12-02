-- Ctrl+X: write all modified buffers and exit.
local brief = require "brief"
for _, b in ipairs(brief.modified_buffers()) do
  if not brief.save_buffer(b.id) then return end
end
app.exit()
