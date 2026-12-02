-- Alt+F: show the file name and position.
local line = ed.pos()
local b = buf.info(buf.current())
ui.message(string.format("%s%s   Line %d of %d", b.name,
  b.modified and " (modified)" or "", line, b.lines))
