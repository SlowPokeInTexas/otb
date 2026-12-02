-- Alt+F2: zoom the current window to fill the screen, or restore the layout.
if win.count() < 2 then ui.message("Only one window.") return end
win.zoom()
