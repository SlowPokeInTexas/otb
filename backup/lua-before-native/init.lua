-- OTB startup script.
-- Runs when the editor starts and again whenever scripts are reloaded (F9).
--
-- Script search path (first match wins, so you can override any file):
--   $OTB_SCRIPTS
--   ~/.config/otb/scripts          (per-user overrides)
--   <program dir>/scripts          (these defaults)

-- Appearance: classic Brief colours. Colours are "#RRGGBB" or LCL names.
app.option("font_name", "Monospace")
app.option("font_size", 11)
app.option("tab_width", 8)
-- files this size (MB) and up are edited from disk through a window of
-- large_window_mb around the cursor instead of being loaded whole
app.option("large_file_mb", 50)
app.option("large_window_mb", 8)
app.option("auto_indent", true)
app.option("tabs_to_spaces", false)
app.option("line_numbers", false)
app.option("bg", "#0000AA")
app.option("fg", "#E0E0E0")
app.option("sel_bg", "#00AAAA")
app.option("sel_fg", "#000000")
app.option("title_bg", "#000055")
app.option("title_fg", "#C0C0C0")
app.option("active_title_bg", "#00AAAA")
app.option("active_title_fg", "#000000")

-- Default Brief key assignments
require "keymap"

-- Menu bar (Multi-Edit layout); see menus.lua
app.set_menu(require "menus")

-- Optional personal additions: put a user.lua in ~/.config/otb/scripts
local ok, err = pcall(require, "user")
if not ok and not tostring(err):find("module 'user' not found", 1, true) then
  ui.error("user.lua: " .. tostring(err))
end
