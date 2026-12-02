-- Brief default keystrokes.
-- Each key runs commands/<name>.lua. Rebind from user.lua with
--   app.bind("Ctrl+S", "write_buffer")   or   app.unbind("Alt+Z")
-- Key names: modifiers in any order (Ctrl+Alt+Shift+...), then a key:
--   A-Z 0-9 F1-F24 Left Right Up Down Home End PgUp PgDn Ins Del Enter
--   Esc Tab Backspace Space KP+ KP- KP* KP/ - = , . ; / ` [ \ ] '

local bind = app.bind

-- cursor movement
bind("Left",        "left")
bind("Right",       "right")
bind("Up",          "up")
bind("Down",        "down")
bind("Home",        "home")          -- x1 line start, x2 top of window, x3 top of buffer
bind("End",         "end_key")       -- x1 line end,   x2 end of window, x3 end of buffer
bind("PgUp",        "page_up")
bind("PgDn",        "page_down")
bind("Ctrl+PgUp",   "top_of_buffer")
bind("Ctrl+PgDn",   "end_of_buffer")
bind("Ctrl+Home",   "top_of_window")
bind("Ctrl+End",    "end_of_window")
bind("Ctrl+Left",   "word_left")
bind("Ctrl+Right",  "word_right")
bind("Alt+G",       "goto_line")

-- scrolling / window positioning
bind("Ctrl+D",      "scroll_down")
bind("Ctrl+E",      "scroll_up")
bind("Ctrl+T",      "line_to_top")
bind("Ctrl+B",      "line_to_bottom")
bind("Ctrl+C",      "center_line")

-- editing
bind("Enter",       "enter")
bind("Ctrl+Enter",  "open_line")
bind("Tab",         "tab")
bind("Shift+Tab",   "back_tab")
bind("Backspace",   "backspace")
bind("Shift+Backspace", "backspace")
bind("Del",         "delete")
bind("Alt+D",       "delete_line")
bind("Alt+K",       "delete_to_eol")
bind("Ctrl+K",      "delete_to_bol")
bind("Ctrl+Backspace", "delete_prev_word")
bind("Alt+Backspace",  "delete_next_word")
bind("Alt+I",       "toggle_insert")
bind("Alt+Q",       "quote")
bind("Alt+U",       "undo")
bind("KP*",         "undo")
bind("Ctrl+U",      "redo")
bind("Ctrl+R",      "repeat_command")
bind("Esc",         "escape")

-- marking and the scrap
bind("Alt+M",       "mark")              -- inclusive stream mark
bind("Alt+A",       "mark_noninclusive")
bind("Alt+L",       "mark_line")
bind("Alt+C",       "mark_column")
bind("KP+",         "copy")
bind("KP-",         "cut")
bind("Ins",         "paste")
-- keyboards without a keypad
bind("Ctrl+Ins",    "copy")
bind("Shift+Del",   "cut")
bind("Shift+Ins",   "paste_clipboard")  -- system clipboard

-- search and translate
bind("Alt+S",       "search_forward")
bind("F5",          "search_forward")
bind("Alt+F5",      "search_backward")
bind("Shift+F5",    "search_again")
bind("Ctrl+F5",     "toggle_case")
bind("Ctrl+F6",     "toggle_regex")
bind("Alt+T",       "translate_forward")
bind("F6",          "translate_forward")
bind("Alt+F6",      "translate_backward")
bind("Shift+F6",    "translate_again")

-- bookmarks
for n = 0, 9 do bind("Alt+" .. n, "drop_bookmark") end
bind("Alt+J",       "jump_bookmark")

-- buffers and files
bind("Alt+E",       "edit_file")
bind("Alt+R",       "read_file")
bind("Alt+W",       "write_buffer")
bind("Alt+O",       "change_output_file")
bind("Alt+B",       "buffer_list")
bind("Alt+N",       "next_buffer")
bind("Alt+-",       "prev_buffer")
bind("Ctrl+-",      "delete_buffer")
bind("Alt+F",       "display_file_name")

-- windows
bind("F1",          "change_window")
bind("F2",          "resize_window")
bind("Alt+F2",      "zoom_window")
bind("F3",          "create_window")
bind("F4",          "delete_window")

-- keystroke macros
bind("F7",          "remember")
bind("F8",          "playback")

-- misc
bind("F9",          "reload_scripts")
bind("F10",         "execute_command")
bind("Alt+H",       "help")
bind("Alt+V",       "version")
bind("Alt+Z",       "shell")
bind("Alt+X",       "exit")
bind("Ctrl+X",      "write_and_exit")
bind("Shift+F10",   "menu")          -- open the menu bar
bind("Menu",        "menu")
