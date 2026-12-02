-- Tab: indents the marked block, otherwise inserts a tab.
if ed.has_selection() then
  ed.cmd("BlockIndent")
else
  ed.cmd("Tab")
end
