-- F10: run a command by name. An empty answer shows a list of all commands.
-- Anything that is not a command name is run as Lua, e.g.  ed.move_to(100)
-- or  =ed.line_count()  to show a value.
local name = ui.prompt("Command: ")
if name == nil then ui.message("") return end
name = name:match("^%s*(.-)%s*$")
if name == "" then
  local list = app.commands()
  local i = ui.choose("Commands", list)
  if i then app.run(list[i]) end
  return
end
for _, c in ipairs(app.commands()) do
  if c == name then app.run(name) return end
end
local code = name
if code:sub(1, 1) == "=" then code = "return " .. code:sub(2) end
local fn, err = load(code, "=command line")
if not fn then ui.error(err) return end
local res = table.pack(pcall(fn))
if not res[1] then ui.error(tostring(res[2])) return end
if res.n > 1 then
  local out = {}
  for i = 2, res.n do out[#out + 1] = tostring(res[i]) end
  ui.message(table.concat(out, "  "))
end
