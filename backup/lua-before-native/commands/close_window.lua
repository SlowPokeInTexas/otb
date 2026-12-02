-- Close the current window (no default key in Brief; F4 is the usual way).
if not win.close() then ui.error("Can't close the last window.") end
