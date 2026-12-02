-- Alt+Z: open a terminal in the directory of the current file.
local dir = ed.filename():match("^(.*)[/\\]") or "."
local sep = package.config:sub(1, 1)
if sep == "\\" then
  os.execute('start "" /D "' .. dir .. '" cmd')
else
  local term = os.getenv("TERMINAL") or "x-terminal-emulator"
  os.execute('cd "' .. dir .. '" && (' .. term .. ' || xterm) >/dev/null 2>&1 &')
end
