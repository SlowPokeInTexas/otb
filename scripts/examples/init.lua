-- Example OTB startup script.
--
-- OTB needs no scripts: every command, the Brief keymap, the menu and the
-- default colours are built in. To customise, copy this file to
--   ~/.config/otb/scripts/init.lua     (Windows: %LOCALAPPDATA%\otb\scripts\init.lua)
-- or to a directory named by $OTB_SCRIPTS. It runs at startup and again on
-- F9 (reload_scripts), each time after the built-in defaults are restored.
--
-- Everything below calls the same Pascal routines the editor's own commands
-- use, so scripted behaviour is identical to the built-in behaviour.

-- Options --------------------------------------------------------------
-- app.option("font_name", "DejaVu Sans Mono")
-- app.option("font_size", 12)
-- app.option("tab_width", 4)
-- app.option("right_margin", 78)        -- centring and paragraph formatting
-- app.option("line_numbers", true)
-- app.option("tabs_to_spaces", true)
-- app.option("persistent_blocks", true)
-- app.option("bg", "#0000AA")           -- colours: "#RRGGBB" or LCL names

-- Keys -----------------------------------------------------------------
-- Any key can run any command, built in or your own:
-- app.bind("Ctrl+S", "write_buffer")
-- app.bind("Ctrl+F", "incremental_search")
-- app.unbind("Alt+Z")

-- Your own commands ----------------------------------------------------
-- A function given to app.define is a command, usable from keys and the
-- menu. (Files in <scripts>/commands/<name>.lua work too.) A command with
-- the name of a built-in replaces it; cmd.<name>() still runs the built-in.

app.define("insert_divider", function()
  local line = ed.pos()
  ed.insert_at(line, 1, "-- " .. string.rep("-", 70) .. "\n")
  ed.move_to(line + 1, 1)
end)
-- app.bind("Ctrl+Alt+D", "insert_divider")

-- Wrapping a built-in: Home that also skips the indentation first.
-- app.define("home", function()
--   local line, col = ed.pos()
--   local indent = #(ed.line():match("^%s*")) + 1
--   if app.consecutive() == 1 and col ~= indent then
--     ed.move_to(line, indent)
--   else
--     cmd.home()
--   end
-- end)

-- Menu -----------------------------------------------------------------
-- app.get_menu() returns the menu as a table; change it and pass it back.
-- local m = app.get_menu()
-- table.insert(m[1], 3, { "Insert &Divider", "insert_divider" })
-- app.set_menu(m)
