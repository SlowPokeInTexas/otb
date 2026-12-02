-- Alt+I: switch between insert and overstrike.
ed.set_insert_mode(not ed.insert_mode())
ui.message(ed.insert_mode() and "Insert mode." or "Overstrike mode.")
