-- Del: delete the marked block, or the character under the cursor.
if ed.has_selection() then
  ed.delete_selection()
else
  ed.cmd("DeleteChar")
end
