-- Alt+H: list key assignments; choosing one runs its command.
local keys = {}
for key, cmd in pairs(app.bindings()) do keys[#keys + 1] = { key, cmd } end
table.sort(keys, function(a, b) return a[2] < b[2] or (a[2] == b[2] and a[1] < b[1]) end)
local items = {}
for i, kc in ipairs(keys) do items[i] = string.format("%-22s %s", kc[2], kc[1]) end
local i = ui.choose("Key assignments (Enter runs the command)", items)
if i then app.run(keys[i][2]) end
