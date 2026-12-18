# OTB — a Brief-style editor

## 0.0.1.25 Fixes the occasionally slow searches. Again it was me trying to fix finding text in large files- I had it use the tags if available.
I now start two searches, one using raw text and the other using a tag, and whichever one wins, that's what we go with.
Oh and there's also a slight change to

***
## An important note about release 0.0.1.21
So I got the "clever" idea to make the default behaviour of otb to use a centralized
tag and configuration file. I did this to stop making .otb directories in whatever sub-directory
you opened the code in. The first time you open otb in 0.0.1.21 if you've opened other project
directories, it might take a *long* time before you see anything because it's consolidating all
tags from all directories you've opened into one (!!!). This took like 90 seconds on my 9950X on
Fedora. Needless to say this was a horrible idea.

In 0.0.1.24 I corrected it in a few ways. First of all I throw up a splash screen that at least lets
you know something is happening when some long (not-very-well-thought-out in this case) process is
slowing down opening the editor. (sorry about that).

A coupe of more changes might actually be more important (again related to the local or centralized configuration storage location)
- If one does choose a centralized repo that requires a bunch of scanning of other directories,
	it does the primary scan first in the foreground, while generating tags for other directories in the background
- otb now asks you which you can prefer to store the configuration db, local or centralized. I highly suggest local.
    You can change this by navigating to File->Settings->All Settings->Files->Where to kep context menu item.

#### TL;DR Please use 0.0.1.24 and avoid *.21, and just to be safe because I can't remember what I changed, *.22 and *.23 as well.


***



## Disclaimer: This is pre-alpha. There's a lot of stuff that doesn't work or is quirky.
I expect that to gradually improve over time.



A multi-window text editor that mimics the behaviour and default keystrokes of
the Brief editor, with a Multi-Edit style menu. It is written in Free Pascal and
is built in the Lazarus IDE.

Every command is implemented in native(Pascal), and any key can be bound
to any command. Lua 5.4 is the scripting layer: the Lua API calls
the same Pascal routines the commands use, so a
script behaves exactly like the editor, and a Lua command can replace or wrap
any built-in one. The editor runs no Lua unless you give it some.

Plain LCL/FCL throughout; GTK2 (Linux) and Win32 are the targets. Eventually Mac
should work too, but I don't own any Macs so it might fall upon someone else to get that
working.

## Binary distributions
Sometime on Thursday 12/3/2026 I'll be adding releases with pre-built binaries for Linux at
least to spare people the painful build process.

## Layout

| File | Purpose |
|---|---|
| `main.pas` / `.lfm` | Main form: tiled window host, message/prompt line, status bar, key dispatch, macros |
| `editorframe.pas` / `.lfm` | `TEditorFrame` (a `TFrame` descendant), one per editor window: title bar plus a `TSynEdit`, and Brief marks |
| `largefile.pas` | Disk-backed document for huge files: piece table over the original file, sparse line index, streaming save |
| `bigfold.pas` | Folding in huge files: the background scan that finds the whole file's folds, and the collapsed ones |
| `buffers.pas` | Buffers. Text lives in a hidden master `TSynEdit`, and windows attach with `ShareTextBufferFrom`, so several windows can show one buffer with shared undo |
| `menubar.pas` | Menu bar; each item names a command, and shows the key bound to it |
| `winlayout.pas` | Window tree (`TSplitPanel` nodes, frame leaves): split, delete, neighbour lookup, edge moves |
| `mdiwin.pas` | MDI mode: `TMdiChild` (caption bar, move/resize, minimize/maximize, a tile tree in its body), cascade / tile / icons, the four-arrow split picker |
| `syntax.pas` | The table-driven lexer behind syntax highlighting, token kinds and their colours |
| `languages.pas` | The language registry: definitions from Lua, matching files to languages |
| `plugins/` | The bundled plugins: the language definitions (clike, pascal, lua, python, shell), with their outline queries (`queries/`) and, once built, tree-sitter grammars (`grammars/`) |
| `plugins.pas` / `pluginloader.lua` | Plugins: finding plugin folders; the loader (Lua, embedded via `pluginloader.inc`, made by `tools/lua2inc.py` or `tools/lua2inc.go`) |
| `gutter.pas` | Script marks in the gutter: per-buffer marks that move with the text, and the gutter column that draws them |
| `treesitter.pas` | Tree-sitter binding (runtime loaded at run time): grammars, outline queries, syntax trees |
| `tools/build-treesitter.sh` | Fetches and builds the tree-sitter runtime and the bundled plugins' grammars |
| `outline.pas` | The outline: the current file's symbols under the project pane's tree (universal ctags or the language's patterns) |
| `taggen.pas` | Generates tags: ctags and tree-sitter jobs in a thread, one per directory at a time (a lock file in the config folder), into the directory's context database; the faster tool first, then the other's set; the automatic runs |
| `tagindex.pas` / `tagdlg.pas` | Reads tags from the context database (both tools' sets, merged) or `tags` files (index, search, finding a tag's line again after edits); the Go to Symbol dialog |
| `tagfirst.pas` | Searches try the tags first: Find, prompted replace, File Find and File Replace start at a name's definition |
| `bracenav.pas` | Block navigation (braces; Pascal begin..end, repeat..until) and word completion from the file |
| `msgpane.pas` | The message pane: Messages, Errors, Console and Find views (and plugins' views) in a collapsible panel above the status bar |
| `viewtabs.pas` | Views: the panes' tab strip (closable tabs, wrapping, right-click list), the text and tree views scripts define, the panes' shared base |
| `viewcmds.pas` | `view_open`, `view_close`, `view_close_current`, `window_new` |
| `findpane.pas` | The message pane's Find tab: a page per File Find, its files and matches, Open All |
| `tagfresh.pas` | Tags that keep up with editing: changed files are tagged again from their text now; a saved file's tags go into the context database |
| `tstags.pas` | A file's tags from tree-sitter (`treesitter.tags` rules), with the check that falls back to ctags; without ctags, every file's (TTSTagger, by the outline query when a language has no tags rules) |
| `projpane.pas` | The side pane: the project view (the start directory's files, the outline under them) and plugins' views, left of the editing windows |
| `oskeys.pas` | The desktop's own keyboard shortcuts (KDE, GNOME, Windows) for the Keyboard dialog and Find Key |
| `context.pas` | Editing context (SQLite): the session, per-file context and tags, in each directory's `.otb/otb.db` or one central `otb.db` (`context_store`); moves older `.otb` folders |
| `ctxnotice.pas` | Asks once where to keep context (central or per directory), and offers to add `.otb/` to a `.gitignore` |
| `sqlite3static.pas` / `third_party/sqlite/` | SQLite, linked into otb: the amalgamation (public domain) and the calls otb uses; `tools/build-sqlite.sh` compiles it |
| `options.pas` | The options by name (`app.option` and the Settings dialog both use it) |
| `settings.pas` | The Settings dialog: category tree, search, `settings.ini`; the Lua `settings` table |
| `diagnostics.pas` | Problems from language servers: underlines, gutter marks, hover tooltips, next / previous / list |
| `includes.pas` | A project's C/C++ include directories (kept with its context): scanned for header directories, given to clangd as `-I` flags |
| `includedlg.pas` | Project > C/C++ Include Directories: the dialog that edits them |
| `welcome.pas` | The Brief keys guide (first start, and Help > Brief Keys Guide) |
| `extdeps.pas` | External programs (ctags, terminal, git, language servers): finding them, how to install them here, telling the user once (Help > External Programs) |
| `build.sh` / `build.cmd` | Build scripts for Linux (Fedora- or Debian-based) and Windows (untested); see BUILDING.md |
| `folding.pas` / `cmdfold.pas` | Code folding: a fold-only highlighter (regex pairs, marked regions that follow edits), the pattern file, the fold commands |
| `cmdmdi.pas` | Window mode commands: `window_mode`, Multi-Edit style split, new / close / next / list MDI windows, arrangements |
| `edcore.pas` | Editor core: caret, text, blocks, scrap, search, buffers, positions (absolute lines, screen columns). Commands and the Lua API are both built on it |
| `commands.pas` | The built-in command table (name → Pascal procedure + help text) |
| `cmdbrief.pas` | The Brief commands (movement, editing, marks/scrap, search/translate, bookmarks, buffers, windows, macros) |
| `cmdextra.pas` | Multi-Edit commands: file, block, text formatting, completion, file find/replace, compiler and error list, calculator... |
| `cmdtools.pas` | File compare (diff), ctags tags, git commands (`vcs_*`; no menu for now), sessions, HTML export, hex view |
| `otbdlg.pas` | Dialog builder: rows bound to named values, recorded in macros and playable from scripts |
| `cmddlg.pas` | The menu's dialogs (Multi-Edit style), calling the same routines as the Brief commands |
| `defaults.pas` | Built-in Brief keymap and Multi-Edit menu layout |
| `keymaps.pas` / `keymaptexts.inc` | Keymaps: the built-in vi, VS Code, Visual Studio and JetBrains (XWin) keymaps, the keymap file format, load/save, and the Keyboard dialog |
| `cmdemul.pas` | Commands the other keymaps need: Shift+arrow selection, line moves, vi modes, operators, counts and the `:` line |
| `appearance.pas` / `mecolors.inc` | Screen colours and fonts: colour templates (Brief Blue and Multi-Edit's), `colors.ini` / `fonts.ini`, the Colors and Fonts dialogs |
| `lsp.pas` / `lspclient.pas` | Language servers: `lspclient` runs one (JSON-RPC over stdin/stdout, reader threads); `lsp` starts them per project root, keeps open files in sync, and has the go-to / references commands, Ctrl+click and the editor's context menu |
| `about.pas` / `licenses/` / `licenses.inc` | Help > About: version, build, and the open-source packages with their licenses (`licenses.inc` is made from `licenses/` by `tools/licenses2inc.py`) |
| `detach.pas` | Gives the terminal back at start-up (forks before the widgetset starts); `--wait` keeps otb attached |
| `instance.pas` | Hands the files on the command line to a running otb started in the same directory, unless `--Ni` |
| `openfiles.pas` | Files dropped on the window or handed over by another otb (`open_files`) |
| `luahost.pas` | Lua state, safe Pascal↔Lua dispatch, user commands (`commands/*.lua` files and `app.define`) |
| `luaapi.pas` | The `ed`, `buf`, `win`, `ui`, `app`, `cmd` tables: thin wrappers over the Pascal routines |
| `lua54.pas` | Minimal Lua 5.4 binding (`liblua-5.4.so` / `lua54.dll`) |
| `keynames.pas` | Converts between key events and names like `Ctrl+PgDn`, `Alt+F5`, `KP+` |
| `scripts/examples/init.lua` | Example user settings (copied to your config by File > Settings > Startup Script) |

## Dependencies

**To run otb:**

- **Lua 5.4** (`liblua-5.4.so` on Linux, e.g. the `lua` / `liblua5.4` package;
  `lua54.dll` beside the exe on Windows). Required.
- **GTK 2** on Linux (otb is built with the LCL's GTK2 widgetset). Windows
  needs `sqlite3.dll` beside the exe (`build.cmd` makes it).

SQLite is built into otb (`third_party/sqlite`, public domain); no system
SQLite library is used to run it, but building it needs a C compiler (below).
See [BUILDING.md](BUILDING.md).

**Universal Ctags** (`ctags`) is optional, but tags are best made with it.
otb starts and edits without it, and still makes tags: tree-sitter does it
instead, for the languages that have a grammar (C, C++, C#, Java,
JavaScript, TypeScript, Go, Rust, PHP, Python, Pascal, Lua, shell, make).
What changes is:

- files of other languages (JSON, Markdown, CSS...) get no tags;
- fewer symbols in some languages: a language with no tags query is tagged
  from its outline query, which leaves out what the outline does (local
  variables, some fields); C and C++ have tags queries and lose little;
- tagging a tree takes longer (about three times as long on the grammars'
  own sources), and a file over 32 MB is passed by;
- the outline still works, from tree-sitter or the language's patterns.

Install it from the system's packages: `sudo dnf install ctags` (Fedora),
`sudo apt install universal-ctags` (Debian / Ubuntu); on Windows (untested)
a `ctags.exe` from the Universal Ctags Windows builds, on the PATH. It must
be **Universal** Ctags (otb is developed with 6.2.1): otb asks it for end
lines (`--fields=+e`) and for the list of files it would tag
(`--print-language`, for tagging on several threads), and Exuberant Ctags has
neither. `tag_configure` sets the command tags are made with, and option
`outline_ctags` the one the outline runs.

Optional, each used only by the feature named:

| Program / library | Used by | Without it |
|---|---|---|
| tree-sitter runtime and grammars (built by `tools/build-treesitter.sh`) | the outline's parser | the outline uses ctags or the patterns |
| Universal ctags (`ctags`; see above) | every tag feature: generating tags, Go to Symbol and tag lookups, tags-first searches; the outline's fallback | no tags: searches are text searches; the outline uses tree-sitter or the patterns |
| a language server per language (`gopls`, `clangd`, `pyright-langserver`, ...; see [Language servers](#language-servers)) | go to definition, references, symbol info, Ctrl+click | `goto_definition` uses a ctags tags file, if any |
| `git` | the `vcs_*` commands (not on the menu for now) | they fail with a message |
| a terminal: `$TERMINAL`, `x-terminal-emulator`, then `konsole`, `gnome-terminal`, `ptyxis`, `xfce4-terminal`, `kitty`, `alacritty`, `foot`, `wezterm`, `xterm` | the `shell` command (Linux) | no terminal opens |

**Help > External Programs** (`external_programs`) lists all of these, the
language servers per language, whether each is installed, and the command
that installs it on this system (the Linux distribution's package manager,
Homebrew, winget, or npm / pip / go / rustup). otb also tells you once: at
its first start, when ctags or a terminal is missing; and the first time
you open a file of a language none of whose servers is installed. What it
has told is kept in `<config dir>/external` (delete a line to be told
again). git is listed, but never reported by itself while the `vcs_*`
commands have no menu.

**To build otb:** see [BUILDING.md](BUILDING.md) for the full list
(compiler, libraries, grammars, language servers) and the Windows status.

- **Free Pascal 3.2.4 and Lazarus 4.8** (`lazbuild`; FPC 3.2.2 builds, but
  most language plugins fail to load), with the LCL's GTK2 widgetset on
  Linux. `lazbuild otb.lpi` builds the binary.
- **A C compiler** (`cc` / `gcc` / `clang`; set `CC` to choose; MinGW `gcc`
  from MSYS2 on Windows). Required: SQLite is compiled from its C source by
  `tools/build-sqlite.sh` (`build.sh` runs it) and linked into otb, so a
  plain `lazbuild` needs that step done first. `sudo dnf install gcc` on
  Fedora, `sudo apt install gcc` on Debian / Ubuntu.

**For the tools in `tools/`** (only needed for what each one makes):

| Tool | Needs | Run it when |
|---|---|---|
| `tools/build-sqlite.sh` | bash and a C compiler: `cc` / `gcc` / `clang` (set `CC` to choose); on Windows `build.cmd` does it with MinGW `gcc` | before the first `lazbuild` (`build.sh` runs it), and after updating `third_party/sqlite` |
| `tools/build-treesitter.sh` | bash, `git` (to fetch the sources) and a C compiler: `cc` / `gcc` / `clang` (set `CC` to choose); MinGW `gcc` from an MSYS2 shell on Windows | building otb from a fresh checkout, or after changing the pinned versions |
| `tools/lua2inc.go` | Go (`go run tools/lua2inc.go`) | after editing `pluginloader.lua`  |
| `tools/lua2inc.py` | Python 3 | the same, if you prefer Python (both write the same `pluginloader.inc`)  |
| `tools/licenses2inc.py` | Python 3 | after changing `licenses/` (a package, its version or its license text) or the pinned tree-sitter versions |
| `tools/make-windows-dist.sh` (`tools/otb.wxs`) | Git Bash, the .NET SDK (WiX 5 comes as the local tool in `dotnet-tools.json`) | `build.cmd dist`: the Windows installer `dist/otb-<version>-x64.msi` (with `zip`, also a zip) |

`tools/build-treesitter.sh` checks for `git` and the compiler before it
starts, and needs network access the first time (to GitHub).

## About otb

otb's version has four levels, `major.minor.patch.build` (e.g. `0.1.0.12`),
kept in `version.inc`. `tools/bump-version.sh` raises it: with no argument
the build number goes up by one, and after `.999` the patch level goes up and
the build starts again at `.0`; `patch`, `minor` and `major` raise that level
and zero the ones below it; `show` prints it. Building never changes it.
Lua sees it as `app.version()`, which returns
the string and then the four numbers.

**Help > About** (`about_dialog`) shows otb's version, when and from which
git commit it was built (set `OTB_GIT` when building to record the
commit, see [BUILDING.md](BUILDING.md); otherwise it says "not recorded"), the compiler, Lazarus and widgetset
versions, and the editors it honours: BRIEF and Multi-Edit. Below that is
every open-source package in the build, with its version: Free Pascal's
run-time library, the LCL, SynEdit, Lua, GTK 2 (on Linux), tree-sitter
and each grammar. Select one to read its license. The Lua and GTK versions
are those of the libraries actually loaded. **Copy Version Info** puts the
version and the package list on the clipboard, for bug reports. Alt+V
(`version`) shows the version on the message line, as in Brief.

To add a package, put its license text in `licenses/`, add a line to
`licenses/index.txt`, and run `python3 tools/licenses2inc.py`.

## Starting otb

`otb [files...]` opens the files (with none, it carries on where the last
session in this directory stopped; see Editing context). Started from a
terminal, otb gives the terminal back at once, as gvim does: it detaches
into a session of its own, so closing the terminal leaves it running. Its
messages are in the message pane, not the terminal.

While an otb is running, `otb [files...]` opens the files in that one and
brings it to the front (with no files, it only comes to the front). Only an
otb started in the same directory takes them: the directory is the editing
session, so a start in another directory is a new instance of its own, as
with `--Ni`. With several running there, the one last used gets them; the first file is shown, or
each gets a window with MDI windows. If otb is in a dialog or a command, the
files open once that is done. An otb that does not answer within five seconds
is passed over, and the files open in a new one.

- `--Ni` starts a new instance, whatever is running: `otb --Ni`, for
  example, for a second window on the same directory's files. (Another
  directory always gets a new instance.)

- `--wait` (or `-f`) keeps it attached until it exits: use it where the
  caller waits for the editor, e.g. `git config core.editor "otb --wait"`.
  `OTB_NO_DETACH=1` does the same for every start. An otb that stays attached
  is always an instance of its own, and takes no files from others.
- `--run file.lua` runs a script once the window is up (it also stays
  attached).
- `--no-context` neither restores nor saves the editing context.

On Windows otb is a GUI program, so the command prompt never waits for it.

`app.option("single_instance", false)` (in `init.lua`) makes an otb take no
files from others. On Linux and macOS instances find each other through a
socket in `$XDG_RUNTIME_DIR` (or a private directory in the temporary one),
one display's apart from another's; on Windows through a window message.

### Dropping files

Files dragged from a file manager onto the window are opened, on Linux,
Windows and macOS: in the tile they are dropped on, or in windows of their
own with MDI windows. Of several, the first is shown. Directories and links
to other machines are refused with a message. macOS also hands over files
opened from Finder this way.

Dropped and handed-over files are opened by the `open_files` command, so a
Lua command of that name replaces what happens; `app.files_to_open()` gives
it the paths. `app.open_files{path, ...}` opens files the same way.

## Customising with Lua

Lua is optional. At startup, and again on **F9** (`reload_scripts`), the
built-in keys, menu and options are set up and then the first `init.lua`
found here runs:

1. `$OTB_SCRIPTS`
2. `~/.config/otb/scripts` (Windows: `%LOCALAPPDATA%\otb\scripts`)
3. `<exe dir>/scripts`

**File > Settings > Startup Script (init.lua)...** (`customize`) opens yours (creating it from
`scripts/examples/init.lua` the first time).

```lua
app.option("tab_width", 4)
app.bind("Ctrl+S", "write_buffer")
app.unbind("Alt+Z")

-- a new command, usable from keys and the menu
app.define("insert_divider", function()
  local line = ed.pos()
  ed.insert_at(line, 1, "-- " .. string.rep("-", 70) .. "\n")
  ed.move_to(line + 1, 1)
end)
app.bind("Ctrl+Alt+D", "insert_divider")
```

A command can also be a file `commands/<name>.lua` in a script directory
(picked up on the next keypress after you save it). A Lua command with the
same name as a built-in one replaces it everywhere (keys, menu, F10), and
`cmd.<name>()` still runs the built-in, so it can be wrapped:

```lua
app.define("home", function()          -- Home: skip the indent first
  local line, col = ed.pos()
  local indent = #(ed.line():match("^%s*")) + 1
  if app.consecutive() == 1 and col ~= indent then ed.move_to(line, indent)
  else cmd.home() end
end)
```

`app.define(name, nil)` removes a definition again. To find a key's name,
press it while it is unbound: the message line says `<name> is not
assigned`. Or run the editor with `OTB_KEYLOG=1`.

## Menu

The menu bar started off resembling the now abandoned Multi-Edit layout (File,
Edit, Search, View, Text, Project, Macro, Tools, Window, Tags, Vcs, Help), but
will be evolving from that somewhat. Each item names a command, so choosing
it is the same as pressing the key bound to that command, and the
key shown next to an item is whatever key is currently bound to it. The few
items with no command yet (View panes, FTP, printing, spell check,
templates, code formatter, add-on packages and similar) say so on the
message line.

Brief keeps all the Alt+letter keys, so the menu bar has no Alt+letter
mnemonics (unless you are foolhardy enough to choose another keymap :-).
All jokes aside, I know keymaps are like religions, which is why I went
through the trouble of starting a modern editor with a working Brief
Keymap.

Open it with the mouse, **Shift+F10** or the keyboard **Menu** key
(the `menu` command); inside an open menu the underlined letters, arrows,
Enter and Esc work as usual.

### Settings

**File > Settings > All Settings...** (command `settings`) opens the Settings
dialog: categories in a tree on the left (Editor, Files, Appearance, Panes,
Outline, Tags, Language Servers, Keyboard, Windows, Folding), the chosen
category's settings on the right, each with a line on what it does and its
`app.option` name. Choosing a parent category shows all of its
sub-categories' settings, under headings.

**Finding a setting.** Type in the search box at the top of the tree
(**File > Settings > Find a Setting...**, **Search > Find a Setting...**,
command `settings_find`, or Ctrl+F inside the dialog). The tree then lists
only the matches, under their categories, and the page shows all of them at
once, ready to change. The search looks at the setting's name, its
description, extra keywords and its Lua name: "squiggles" finds *Show
problems*, "dark" finds *Color template*, "tab_width" or "tabwidth" finds
*Tab width*. When no word matches whole, it tries parts of words, then the
letters in order ("lnnum" finds *Line numbers*). Enter in the search box
goes to the best match's control; Down moves into the tree; Esc clears the
search.

Some entries are buttons that open the older dialogs (Colors, Fonts,
Keyboard, Layout, Window Mode, Fold Rules...); the Settings dialog keeps
what you changed and closes first.

**OK** or **Apply** applies the changes and keeps them in `settings.ini` in
the configuration directory, which is applied at every start **before**
`init.lua` (so `init.lua` still has the last word). Colours and fonts go to
`colors.ini` and `fonts.ini`, as the Colors and Fonts dialogs keep them;
settings that already keep themselves (automatic tags, the bookmark scope,
the panes and the outline view) are not written to `settings.ini`. A change
made with `app.option` or a toggle command lasts for the session, as
before.

In Lua: `settings.list()` → every setting as `{key | command, category,
caption, help, kind, choices, saved}`; `settings.find(text)` → the matches,
best first, as the dialog finds them; `settings.get(key)` (as
`app.option(key)`); `settings.set(key, value)` sets it **and keeps it**, as
the dialog does; `settings.show([search])` opens the dialog (waits until it
is closed); `settings.file()` → the path of `settings.ini`.

### Dialogs

Questions are asked in dialogs laid out like Multi-Edit's, from the menu
and from keys alike. A key bound to a Brief prompt command runs its dialog
instead: F5 / Alt+S Search, Alt+F5 search backward, F6 Translate,
Alt+F6 translate backward, Alt+G Goto Line, Alt+J (and `drop_bookmark` run
without a digit) the mark dialogs, Alt+F10 Execute Compiler, and the same for
`clear_bookmark`, `file_find`, `file_replace`, `expression_highlight`,
`math_operation`, `sort_text`, `change_case`, `calculator`,
`execute_command` and `layout`. The menu shows those keys on the dialog
items. A command you define in Lua under one of those names is run as it is.
The table is scriptable: `app.dialog_command(cmd)` → its dialog command or
nil, `app.set_dialog_command(cmd, dialog)` (nil: the key runs `cmd`
itself), `app.dialog_commands()` → the whole table, and
`app.reset_dialog_commands()` (reloading scripts resets it too).
`app.option("dialogs", false)` in `init.lua` brings back Brief's message
line prompts. The dialogs gather the settings and then run the same Pascal
routines as the line-prompt commands, so both behave alike:

- **Search** (Search Forward / Backward, Translate Forward / Backward, File
  Find, File Replace, Global Expression Highlight, Search Options): one
  tabbed dialog — Find, Replace, File find, File replace, Hilite, Options —
  with history drop-downs, Mode (literal / regular expression / word), and
  backward, case sensitive and global (whole file) options. **Replace** with
  *Prompted replace* asks at each match in a small Replace / Skip / Non Stop
  / Replace and Stop box; **All** replaces without asking. A one-line block
  is offered as the search text.

  **Tags first.** When the text is a name (`Foo`, `Foo.Bar`, `Foo::Bar`) the
  tags know (Tools > Generate Tags), the searches start where it is defined,
  then fall back to the text as usual. With no tags, or for other text,
  nothing changes. Case follows the case option.
  - *Find* (and Search Forward / Backward on the message line) goes to the
    name's definition in this file, the next one in the search's direction
    when there are several. **Search Again** then finds where it is used.
    From a line that defines it, Find searches the text at once.
  - *Prompted replace* asks at the definition in this file first, then goes
    on from the cursor (or the top) as usual; the definition is not asked
    about twice.
  - *File find* lists the definitions in the tree first (marked
    `[definition]`), then the other matches, so Next Error (Ctrl+N) goes to
    the definition first.
  - *File replace* does the files with a definition first.

  **File Find results** go to the message pane's **Find** tab (`show_find`),
  a page per search (the last 20 are kept), each named after what was
  searched for. A page says what was searched for, where, in which files and
  with which options, and lists the files that matched, each with its
  matches beneath it (definitions first). Click a match, or press Enter on
  it, to go there; click a file to go to its first match. **Open All**
  (`find_open_all`) opens every file the search found; **Close**
  (`find_close`) drops the page, and the pane's Clear drops them all. The
  editor stays on the file you were in, and Next / Previous Error (Ctrl+N /
  Ctrl+P) still step through the latest search.
- **Goto Line Number** (line and column), **Set / Clear Random Access
  Mark** (bookmarks 0-9, a-z with where each one is).
- **Retrieve Random Access Mark** (`get_mark_dialog`, also Alt+J): the
  bookmarks in a list (name, file name, line, full path; hovering a row
  shows the whole path) over a preview of the text around the selected one,
  with the bookmark's line highlighted. Enter or a double-click goes there,
  typing a bookmark's name selects it, Esc cancels. Played back from a
  macro or `app.play` as `{dialog={name="a", action="ok"}}`.
- **Text**: Layout (indent style, tab spacing, right margin, display
  options), Text Sort (key column and length, marked block only, ignore case,
  ascending / descending), Change Case.
- **Edit**: Math Operation (+ - * / on the marked numbers).
- **File**: Properties. **Macro**: Run (command list or a line of Lua).
  **Tools**: Execute Compiler (command, directory, save first), Calculator.

Every other question a command asks is a dialog too: Fill Block, Fill Series (start and increment together),
Align Operators, Convert Tabs, Revert, Close / Close All / Exit with unsaved
changes, Split / Unsplit / Adjacent window and Resize (a four-arrow picker;
Adjacent, F1, just switches when there are only two panes), the Session Manager and Recorded Macros actions, the Tags prompts
(tag name, wildcard scan, project scan, ctags command), the Vcs commit
message, checkout confirmation and user id, Help search, the per-match
question of Shift+F6 (translate again), and `ui.prompt` in scripts (an
optional third argument is the dialog title). With `dialogs` off they ask on
the message line unless chosen from the menu.

Some things still use the message line, as there is no dialog for them:
incremental search (it reads keys as you type), Ctrl+R repeat count and the
key to repeat, Alt+Q quote (the next key), moving a window edge with the
arrow keys, multi-key bindings (`Ctrl+K ...`), `ui.get_key`, and the vi
keymap's own `:` command line and `/` `?` searches.

The dialogs are commands too (`search_dialog`, `translate_dialog`,
`file_find_dialog`, `sort_dialog`, `layout_dialog`, ... — see the command
list), so `app.bind("Alt+S", "search_dialog")` gives a key the dialog.
Choosing a menu item while recording a keystroke macro records it, dialog
answers included.

Changing it from `init.lua`:

```lua
local m = app.get_menu()                 -- the same format set_menu takes
table.insert(m[1], 3, { "&Duplicate Line", "duplicate_line" })
app.set_menu(m)
```

Entries are `{ "Caption", "command" }`, `{ "Caption", entry, entry, ... }`
(a submenu) or `"-"` (a separator).

### Files changed outside the editor

Every open file is looked at once a second. One that changed on disk is
reloaded: only the lines that differ are edited, as one undo step, so the
cursor of every window stays on its text, and bookmarks and folds stay put. A file with
unsaved changes is not reloaded; a message says it changed. Saving it asks
before overwriting the file (`buf.save` in scripts does not ask), and
`revert` takes the disk's text. A large file is opened
again at the same line, which clears its undo history. `check_files` looks
now; `toggle_auto_reload` or `app.option("auto_reload", false)` turns it off.

### Multi-Edit commands

- **File**: new, open file under cursor (`name:line` and `name(line)` jump
  to the line), revert, recently closed (kept in the config directory), save
  as, save copy as, save all, save block, close all, sessions (save and
  reload sets of open files).
- **Edit**: append / cut and append to the scrap, paste special (scrap or
  clipboard as stream, lines or column), show scrap, select all, end marking
  (the block stops following the cursor), persistent blocks (off: typing
  replaces the block, moving drops an ended block), math on a block of
  numbers (result goes to the scrap).
- **Block operations**: indent, undent, delete, clear (blank out), fill with
  characters, fill up / down (copy the end line through the block), fill
  paragraph (copy down to the next blank line), fill series (numbering; start
  and step guessed from the block, `0x` gives hex), smart fill, align
  operators (`=` lines up `:=`, `+=`, ... by their first character).
- **Search**: incremental search (Alt+N / Alt+P next / previous, Enter keeps
  the place, Esc goes back), word completion backward / forward / extend,
  file find and file replace (recursive, `;`-separated masks; replaced files
  are left open and unsaved), search options, global expression highlight,
  marker stack push / pop, clear bookmark (`*` clears all).
- **Text**: layout settings, ruler (shows the caret column and
  right margin), sort (key column and length, descending, ignore case),
  convert tabs, centre, change case, time/date, page break, reformat /
  justify / unjustify paragraph (at `right_margin`), file compare side by
  side with next / previous difference, unified diff report, composite diff,
  hex view (read-only dump in a `*hex*` buffer).
- **Macro**: run a command or Lua (F10), load a Lua file, recorded macros
  (save the keystroke macro under a name, play, load or delete it).
- **Tools**: execute compiler (Alt+F10; output in `*compile*`; `$f` is the
  file name) and next / previous error (Ctrl+N / Ctrl+P, also for file find
  results; gcc, FPC/Delphi and MSVC message formats), match bracket or
  `begin`/`end`, comment / uncomment (by file type), HTML export, ASCII
  table (a 16 x 16 grid; inserts a character, number, C escape or HTML
  entity), calculator (a tape, Bin/Oct/Dec/Hex, And/Or/Xor/Shl/Shr/Mod/Not,
  memory; Paste inserts the result), notebook.
- **File > Settings**: keyboard (edit, create, switch and save keymaps),
  display colors and fonts, and the startup script (init.lua).
- **Window**: hide closes the window; the overlapping-window items (cascade,
  tile, link...) explain that OTB's windows are tiled.
- **Help**: Brief Keys Guide (`welcome`: how Brief's keys are laid out,
  with the keys in use; it also opens by itself the first time otb runs on
  a system), contents (this README), External Programs (`external_programs`:
  ctags, a terminal, git and each language's server, whether each is
  installed and how to install it here), search it, command list with
  descriptions, key list.

## Window modes

There are two window modes. **Brief** (the default) tiles the whole window
area. **MDI** (Multi-Edit style) gives overlapping child windows, and every
child is tiled on its own. Switch with File > Settings > Window Mode
(`window_mode`). The choice is remembered (in the config directory's
`windowmode` file); Lua's `win.set_mode("mdi")` switches without saving.

In MDI mode:

- Edit File (Alt+E) and New open a new window. A file that already has a
  window goes to that window. The empty window shown at start-up is reused.
- **Split** (F3, `create_window`). The first split maximizes the window and
  asks for a file. Cancel splits the same file. The new tile goes on the
  right. Each later split first asks for the side with a four-arrow
  picker (arrow keys, Esc cancels), then asks for the file.
- Each tile shows any buffer. Drag the splitters, or use Resize (F2), to
  size the tiles. Unsplit, Adjacent and Close work on the tiles inside
  the active window. Closing the last tile closes the window. A window
  with one tile shows its file in the caption, and a split one lists
  every file it shows.
- Windows move by their caption and resize by their border. Double-click
  the caption to maximize or restore. Zoom (Alt+F2) also maximizes or
  restores. While one window is maximized, the next one you open or
  activate is maximized too.
- Window menu: New Window (`new_window`: a file, or Cancel for the current
  one), Close Window (`close_mdi_window`), Next Window (`next_mdi_window`,
  `prev_mdi_window`), Go to Window (`window_list`), Cascade, Tile Vertical
  (side by side), Tile Horizontal (stacked), Minimize All, Arrange Icons.
  There are also `maximize_window`, `minimize_window` and `restore_window`.
- A file closes with its last view. When Close, Hide, Unsplit or a
  window's close button would remove the last tile showing a file, that
  file closes too. A modified file asks Save / Close Without Saving /
  Cancel first, and Cancel leaves everything as it was. Switching a tile to
  another buffer (Next Buffer and the like) does not close anything, and
  Lua's `win.close()` / `win.delete()` only remove views.

Switching back to Brief keeps the active window's tiles. The other windows
close, and their files stay open.

## Keymaps

Brief is the default keymap. **File > Settings > Keyboard...** creates (from
scratch or from another keymap), switches, edits, saves and resets keymaps;
the `load_keymap` command just switches. The choice is remembered. A saved copy of the Brief keymap
(`keymaps/brief.keys`) still gets keys added to the built-in one later,
when the key is free in it and the command has no key there.

| Name | Keymap |
|---|---|
| `brief` | Brief (the default; the table below) |
| `vi` | vi: normal, insert and visual modes, counts, operators |
| `vscode` | Visual Studio Code |
| `vstudio` | Visual Studio |
| `xwin` | JetBrains IDEs, "Default for XWin" |

Every keymap keeps Shift+F10 for the menu. The editors' common keys are
there (Shift+arrow selection, Ctrl+C/X/V/Z, Ctrl+F, Ctrl+S...), mapped onto
OTB's commands: VS Code's Ctrl+Shift+K deletes the line, Alt+Up/Down move
it, Ctrl+K Ctrl+C comments; JetBrains' Ctrl+Y deletes the line, Ctrl+D
duplicates it, Ctrl+Shift+3 / Ctrl+3 set and go to bookmark 3. Features an
IDE has and OTB doesn't (refactoring, debugging) are not bound.

**vi** starts in normal mode (the status bar shows NORMAL or VISUAL, and the
cursor is a block). It has h j k l, w b e, 0 ^ $, gg G, %, H L, Ctrl+F/B; i a
I A o O R; x X D C s S Y p P r ~ J u Ctrl+R; the operators d c y > < with
any motion and counts (`3dd`, `d2w`, `5G`); / ? n N * #; v V Ctrl+V with
d y c > < J u U ~; Ctrl+W s v h j k l w c; ZZ; m and ' for bookmarks (0-9).
`:` takes a line number, `w`, `q`, `q!`, `wq`, `x`, `wa`, `e file`, `e!`,
`r file`, `[range]s/pat/rep/[gi]` (regular expressions, `%` for every
line), `noh`, `bn`, `bp`, `bd`, `ls`, `sp`, `vs`, `set nu|nonu|ts=4|ic|et|ai`,
or any OTB command name. There are no named registers, `.` or text
objects.

### Editing a keymap

In the Keyboard dialog pick a keymap and select a command (or type in
Filter: every word you type must appear, in any case, in the key, the
command's name or its description, so "block brace" finds the brace
commands). **Commands without a key** (the checkbox beside Filter, on by
default) also lists every command this keymap has no key for, in pale rows,
so any command can be found and given one. The list has a row per command: its **Key**, an **Alternate** key
(a third or later key follows it after a comma), the **Mode**, and
**Conflicts With**. Click in **Key** or **Alternate** and press the keys
(two in a row make a sequence such as Ctrl+K Ctrl+C; untick Capture keys to
type a name instead), choose the **Command**, and **Bind**: the two become
the command's key and alternate. A key another command already has can be
moved to this one or kept on both. **Remove** takes all the command's keys
away. A **Mode** of `normal` or `visual` binds in vi's modes.

Rows are green, or light red when a key conflicts: it runs another command
too (the last binding in the keymap wins), or it starts a longer key
sequence, which then takes it over (`Ctrl+K` alone never runs while
`Ctrl+K Ctrl+C` is bound). The conflicting key is bright red and **Conflicts
With** names the other commands; the count is shown beside Filter. Two
lines for one key in a keymap file are both kept, as a conflict; a line
for a key that an `@include`d keymap binds replaces it, as before.

**Desktop shortcuts** (the checkbox beside Filter) lists the keys the
desktop takes for itself, in grey, with where they come from in Mode: KDE
Plasma's global shortcuts (`~/.config/kglobalshortcutsrc`, as System
Settings shows them), GNOME's (`gsettings`: window manager, shell and media
keys), Ctrl+Alt+F1..F12 (virtual consoles) on Linux, and the fixed ones on
Windows. OTB never sees such a key, so a binding on it (or on any key of a
sequence) is a conflict too. The Windows key is named `Meta` on KDE, `Win` on
Windows and `Super` elsewhere; OTB's keymaps cannot bind it.

**Find Key...** (also the `find_key` command) asks for a key:
press it (or untick Capture keys and type a name such as `Ctrl+Shift+K` or
`Meta+L`) and it lists what runs it in every mode, the sequences it starts
(press the next key to follow one), and the desktop shortcut on it, if any.
From the Keyboard dialog, **Show in List** (or a double-click) selects the
command's row. `find_key` looks in the bindings in effect, including
`app.bind` changes. **Save** writes the keymap (a
built-in one becomes your copy, which **Reset** undoes); **Save As** makes
a new one; **Use this keymap** switches to it.

**Bind** is enabled only once the keys typed would change the command's
keys. **Bind** and **Remove** change the dialog's copy only (the status beside
the checkboxes says "unsaved changes"): **Save**, or **Save Key Bindings**
when the dialog asks on closing, writes them, and the keymap in use takes
them at once. **Discard Changes** drops them.

Keymaps are saved per user, the same in every directory, in
`<config>/keymaps/<name>.keys` (`<config>` is `app.config_dir()`, usually
`~/.config/OTB`; the keymap in use is named in `<config>/keymap`), text you
can also edit by hand:

```
# my keys
@name My Keys
@include vscode          # start from another keymap
Ctrl+Q = exit
Ctrl+K Ctrl+T = version  # a key sequence
[normal]                 # bindings for a mode (vi); [] ends the section
Shift+4 = end_of_line
```

Key names are US-layout: `Shift+4` is `$`, `Shift+;` is `:`, `Shift+/` is
`?`. `init.lua` runs after the keymap loads, so `app.bind` there still
wins; `app.save_keymap("name")` saves the keys in effect, including those
changes.

## Default keys (Brief)

| Key | Command | Key | Command |
|---|---|---|---|
| Alt+A | non-inclusive mark | F1 + arrow | change window |
| Alt+B | buffer list | F2 + arrows | resize window edge |
| Alt+C | column mark | F3 + arrow | create window |
| Alt+D | delete line | F4 + arrow | delete window |
| Alt+E | edit file | Alt+F2 | zoom window |
| Alt+F | file name / position | F5 / Alt+S | search forward |
| Alt+G, Ctrl+G | go to line | Alt+F5 | search backward |
| Alt+H | key list (Enter runs one) | Shift+F5 | search again |
| Alt+I | insert/overstrike | Ctrl+F5 / Ctrl+F6 | case / regex toggle |
| Alt+J | jump to bookmark | F6 | translate forward |
| Alt+K | delete to end of line | Alt+F6 / Shift+F6 | translate back / again |
| Alt+L | line mark | F7 / F8 | record / play macro |
| Alt+M | inclusive mark | F9 | reload scripts |
| Alt+N / Alt+- | next / previous buffer | F10 | run a command or Lua |
| Alt+O | change output file | Home ×1/2/3 | line / window / buffer start |
| Alt+Q | quote next key | End ×1/2/3 | line / window / buffer end |
| Alt+R | read file at cursor | Ctrl+PgUp/PgDn | top / end of buffer |
| Alt+U, KP* | undo | Ctrl+Home/End | top / bottom of window |
| Ctrl+U | redo | Ctrl+D / Ctrl+E | scroll down / up |
| Alt+W | write (block if marked) | Ctrl+T / B / C | line to top / bottom / centre |
| Alt+X | exit | Ctrl+R | repeat next key N times |
| Ctrl+X | write all and exit | Ctrl+Enter | open line |
| Alt+0..9 | drop bookmark | Ctrl+- | delete buffer |
| KP+ / KP- / Ins | copy / cut / paste scrap | Shift+Ins | paste system clipboard |
| Ctrl+Ins / Shift+Del | copy / cut (no keypad) | Esc | remove mark |
| Alt+F10 | compile | Ctrl+N / Ctrl+P | next / previous error |
| Alt+T | complete the word (again: next) | Ctrl+[ / Ctrl+{ | to the block's opening brace |
| Shift+F10, Menu | open the menu bar | Ctrl+] / Ctrl+} | to the block's closing brace |
| Ctrl+Alt+G | the file's fold rules | Ctrl+Shift+G | a fold rule from the marked block |

**Blocks.** Ctrl+[ or Ctrl+{ (`match_open_brace`) goes to the opening brace
of the block the cursor is in; Ctrl+] or Ctrl+} (`match_close_brace`) to its
closing brace. On a brace already, they go to its partner (from `}` to its
`{` and back); pressed again they go out one block at a time. In Pascal the
braces are `begin`, `case`, `try`, `asm`, `record`, `class`, `object` and
`interface` types ... `end`, and `repeat` ... `until` (not `class function`,
`of object`, `= class;` forward declarations, the unit's `interface`, nor a
variant record's `case`). Braces and words in comments and strings don't
count: the language's own colouring lexer says where those are. Other
languages use `{ }`. `match_structure` still jumps between the two ends of
any bracket or `begin` / `end` the cursor is on.

**Word completion.** Alt+T (`complete_word`) completes the word before the
cursor with a word of the file that starts with it: the nearest one before
the cursor, or if there is none, the nearest one after it. Press it again
straight away for the next one (all the matches before the cursor, nearest
first, then those after it); after the last one the word goes back to what
you typed. Matching is by case first; if no word matches with the same case,
any case. Translate stays on F6 (Alt+T was its second key; a saved copy of
the Brief keymap where Alt+T still runs translate gets the new command, one
where you changed Alt+T keeps yours).

File names are chosen in the system file dialog (Alt+E, Alt+R, Alt+O,
Alt+W with a mark, and writing an untitled buffer). Cut and paste work in the
dialog's fields (Ctrl+L opens its location box). If the clipboard holds a
path or `file://` URI, for example a file copied in the file manager, the
dialog opens on that file. In macros the chosen name is recorded and replayed.

Copy and cut with no mark act on the current line, as in Brief. A line scrap
is pasted above the cursor line, and a column scrap is pasted as a rectangle.
A mouse selection becomes a mark, so the keys extend it; a plain click drops
it. The click that brings otb to the front from another program's window
places the cursor but selects nothing (with a mark set by a command it leaves
the cursor and the block alone).

### Working on buffers that are not shown

`ed.*` functions and commands (`app.run`, `cmd.*`) work on the active
window. `buf.with(id, fn, ...)` runs `fn` with all of them working on buffer
`id` instead, through an invisible view of its own. Nothing on screen moves.
`with` returns what `fn` returns, and `fn`'s edits form one undo step in
that buffer. `win.with(view, fn, ...)` does the same with an existing view
(window), including that view's own caret and selection.

```lua
local log = buf.find("build.log")
local first = buf.with(log, function()
  ed.move_to(1, 1)
  if ed.search("error") then return ed.line(ed.pos()) end
end)
if first then ed.set_scrap(first) end
```

Inside `with`, anything that changes the window layout or the shown buffer
raises an error: split, zoom, close window, `buf.show`, and switching
buffers. So does closing the target buffer. The target is released even
when `fn` fails. `with` calls can be nested.

## Folding

Folds come from two places:

- **Fold regions you mark.** Mark lines and use Text > Folding > Fold
  Marked Block (`fold_block`, also Text > Collapse). The first line stays
  visible with a `...` after it. Regions belong to the buffer and move with
  the text when lines are inserted or deleted above or inside them.
  Remove Fold Region (`remove_fold`) and Clear Fold Regions
  (`clear_folds`) take them away again.
- **Regex pairs.** A line matching a pair's *begin* expression opens a
  fold, and a later line matching its *end* expression closes it. Pairs
  nest, and an end closes any folds opened inside it that are still open.
  Matches are found anywhere on a line, including in strings and comments.
  The pairs are set per file type in the fold pattern file. Text > Folding >
  Fold Patterns (`fold_patterns`) opens it, and saving it applies it to
  every open buffer. A bad expression is reported, and the old pairs stay.

  ```
  [*]                       # every file
  begin: #region\b
  end:   #endregion\b

  [*.c *.h *.cpp]           # any number of globs
  begin: \{
  end:   \}

  [*.pas *.pp]
  begin: (?i)\b(begin|case|try|asm|record)\b
  end:   (?i)\bend\b
  ```

  A file's language adds its own pairs (see Languages), and the pattern
  file's pairs are added to them. The built-in pattern file only has the
  `#region` and `{{{` / `}}}` markers for every file. `buf.set_fold_patterns(id,
  {{"begin", "end"}, ...})` gives one buffer its own pairs, and `nil` goes
  back to the file.

To fold and unfold, use Toggle Fold (`toggle_fold`), Unfold (`unfold`),
Fold All (`fold_all`) and Unfold All (`unfold_all`), or click the [+] / [-]
in the gutter. Folding a line folds the innermost fold around the
cursor. The fold column shows whenever the gutter does; the `fold_gutter`
option hides it. Each window keeps its own collapsed folds, and a buffer
remembers them when another buffer is shown in its window. Moving the
cursor into a folded part (Go To Line, search) opens it. Large files fold
too, in their own way (see Huge files).

The Brief keymap leaves the fold commands unbound; use the Text >
Folding menu or `app.bind`. The other keymaps bind their usual keys:
vi `zo zc za zR zM zd zE` and `zf` in visual mode; VS Code `Ctrl+Shift+[`
/ `]`, `Ctrl+K Ctrl+L / 0 / J / , / .`; Visual Studio `Ctrl+M Ctrl+M / O
/ L / P / H / U`; JetBrains `Ctrl+KP-` / `Ctrl+KP+`, with Shift for
all, and `Ctrl+.`.

## Languages

A buffer's language says what otb knows about it: its comments, its fold
pairs, how to build it and how to read its compiler's errors. Languages
come from plugins (the bundled ones are in `plugins/` next to otb: C and
its relatives, Pascal, Lua, Python, shell and makefiles, Markdown) or from
`init.lua`:

```lua
lang.define("nim", {
  name = "Nim",
  files = { "*.nim", "*.nims" },        -- globs, or exact names like "Makefile"
  first_line = [[^#!.*\bnim\b]],        -- tried when no glob matches
  comment = "#",                        -- line comment (Comment command)
  block_comment = { "#[", "]#" },       -- or a list of {open, close}
  folds = { { [[:\s*$]], [[^\S]] } },    -- {begin, end} regex pairs
  build = "nim c $f",                   -- $f is the file
  errors = { [[^(.+?)\((\d+), (\d+)\)]] }, -- group 1 file, 2 line, 3 column
})
```

`align_tables = true` (the Markdown plugin sets it) shows Markdown tables
with their columns lined up: the space before each `|` is drawn wider, the
text itself is not changed, and the caret steps over the extra space as it
does over a tab. The `table_view` option (Settings > Editor/Text) turns it
off everywhere. Text > Align Markdown Table changes the text instead.

- **Which language.** An exact file name beats any glob, a more specific
  glob beats a looser one, and between equals the later definition wins,
  so `init.lua` can take over a plugin's files. With no glob match, the
  `first_line` expressions are tried on line 1 (`#!` lines). Tools >
  Language (`set_language`) sets a buffer's language by hand, or puts it
  back to automatic. The Properties dialog shows it.
- **What uses it.** Folding (the language's pairs, then the pattern
  file's). Comment (`comment`; files without a language fall back to a
  table of extensions). Compile: the prompt offers the command last used
  for that language, else the language's `build`, else the last command.
  Next Error tries the language's `errors` expressions before the generic
  ones (gcc, FPC, MSVC).
- **Changes apply at once.** Defining or removing a language updates every
  open buffer. A reload rebuilds the registry from the plugins and
  `init.lua`. A bad expression is refused when the language is defined.
- **Other fields** are kept: `lang.get(id)` returns the table a language
  was defined with, for plugins to share settings otb does not use yet.

### Syntax highlighting

A language's lexer colours its files. It is described by more fields of
the same table:

```lua
lang.define("nim", {
  -- ... files, comment, block_comment, folds as above ...
  case_sensitive = true,                       -- for the word lists (default true)
  keywords  = { "proc", "let", "var", "if", "elif", "else", "for", "in" },
  types     = { "int", "string", "seq" },
  builtins  = { "echo", "len" },
  constants = { "true", "false", "nil" },
  variables = { },                             -- (words; rules usually find these)
  strings = {
    { ', ', multiline = true },        -- runs on to later lines
    { '"', '"', escape = "\\" },               -- \" does not end it
    "'",                                       -- open = close, no escape
  },
  line_comments = { "#" },                     -- more than `comment`
  word_chars = "",                             -- characters words may also have
  rules = {                                    -- regexes, tried first, in order
    { [[\{\.[^}]*\.\}]], "preprocessor" },      -- {. pragma .}
  },
})
```

At each place on a line the lexer tries, in order: the rules, the block
comments, the line comments, the strings, a number, a word (looked up in
the lists), and otherwise an operator character. A block comment or
`multiline` string that is not closed carries on to the next lines.

Token kinds: `comment`, `string`, `number`, `keyword`, `type`, `builtin`,
`constant`, `preprocessor`, `operator`, `variable`, `text`. Their colours
are options: `app.option("syn_keyword", "#FFFFFF bold")` (a colour,
`bold`, `italic`; `none` is the normal text colour), and
`app.option("syntax", false)` turns colouring off. The defaults suit the
Brief blue.

With a lexer, a language's fold pairs no longer match inside comments and
strings (a `{` in `"..."` or `/* ... */` opens nothing), except at a
comment's own delimiters, so a `--[[` ... `]]` fold still works. Pattern
file pairs match anywhere, as `#region` usually sits in a comment.

Every bundled language has keyword lists and the rules it needs (the C
preprocessor, Pascal `{$directives}` and `$FF`, Rust lifetimes and macros,
shell and make variables, Python decorators, JSON keys, ...). Large files
are coloured too (see Huge files).

`lang.tokens(id, line[, state])` → `{ {kind, text}, ... }, end_state`
shows what the lexer makes of a line; `ed.token_at([line[, col]])` →
`kind, text` what the editor shows.

Lua: `lang.define(id, spec)`, `lang.remove(id)`, `lang.get(id)`,
`lang.list()` → `{id, name, files}` per language, `lang.detect(name[,
first_line])` → id, `buf.language([id])` → `id, set_by_hand`,
`buf.set_language(id, lang|nil)`.

## Plugins

A plugin is a folder with a `plugin.lua`. otb looks in `$OTB_PLUGINS`
(folders separated by `:`), then `<config dir>/plugins`, then the bundled
plugins, found from where the otb binary is. otb tries, relative to the
binary's folder, `plugins`, `../share/otb/plugins`, `../lib/otb/plugins` and
`../plugins` and takes the first that exists. It checks the binary's real
location (symlinks followed), then the path it was started by, so an otb
in `/usr/local/bin`, a symlink to a build tree, or a binary in a `build/`
subfolder all find their plugins. If two folders hold a plugin of the same
name, the earlier one wins and the other is listed as shadowed.

```lua
-- plugins/wordcount/plugin.lua
local util = require "util"          -- wordcount/util.lua or wordcount/lua/util.lua
return {
  version = "1.0",
  description = "Counts words",
  api = 1,                           -- the plugin API it was written for
  requires = { "otherplugin" },      -- activated first; optional
  activate = function(ctx)
    ctx.command("word_count", function() ui.message(util.count()) end, "Count words.")
    ctx.bind("Ctrl+Alt+W", "word_count")
    ctx.menu("Tools", "&Word Count", "word_count")
    return { count = util.count }    -- exports: plugin.get / ctx.use
  end,
  deactivate = function() end,       -- before a reload or exit; optional
}
```

- **Loading.** Plugins load at startup, after the built-in defaults and
  before `init.lua`, so `init.lua` can change what they set up. A reload
  (`app.reload()`, Tools > Reload Plugins) starts a fresh Lua state and
  loads them all again.
- **Isolation.** Each plugin runs in its own environment, so its globals
  stay private while the whole otb API is visible. A plugin that fails to
  load (syntax error, error in `activate`, a missing or failed `requires`,
  or a newer `api` than otb has) is skipped and reported, and the rest
  load. Commands it registered before failing are removed.
- **`ctx`.** `ctx.command(name, fn[, help])`, `ctx.bind(key, command)`,
  `ctx.language(id, spec)` (as `lang.define`), `ctx.view(spec)` (as
  `view.define`, the plugin its owner: a tab in the message pane or the side
  pane, see [Views](#views)),
  `ctx.menu(path, caption, command)` (`path` like `"Tools/Pascal"`; missing
  menus are made; caption `"-"` adds a separator), `ctx.log(...)`,
  `ctx.use(name)` (another plugin's exports), `ctx.name`, `ctx.dir`.
  These calls are recorded per plugin. Plugins can still call the rest of
  the API (`app`, `ed`, `buf`, ...) directly.
- **Native code.** `require "name"` also loads `name.so` from the plugin
  folder through its `luaopen_name` function: an ordinary Lua C module,
  which reaches otb through the Lua API. Native code runs inside otb, so
  a crash in it takes otb down.
- **Turning plugins off.** Tools > Manage Plugins (`manage_plugins`) lists
  every plugin with its state (`+` active, `-` disabled, `!` failed);
  Enter enables or disables the selected one and reloads.
  Disabled names are kept in `<config dir>/plugins.disabled`.

Lua: `plugin.list()` → `{name, version, description, dir, state, error,
api, requires, commands, keys, menus, languages, shadowed, log}` per plugin,
`plugin.info(name)`, `plugin.get(name)` (exports), `plugin.enable(name[,
reload])`, `plugin.disable(name[, reload])` (`reload` false: only
remember), `plugin.reload()`, `plugin.dirs()`, `plugin.api`.

The loader itself is Lua (`pluginloader.lua`), embedded in otb as
`pluginloader.inc`. After editing it, run `python3 tools/lua2inc.py` or
`go run tools/lua2inc.go` (they write the same file).

## Project pane and gutter

The **side pane** on the left of the editing windows has a tab per view
(see [Views](#views)): the **project** tab, named after the project's
directory, and the views plugins add. The project tab shows the directory
otb was started in as a tree (directories first; hidden `.names` left out),
with the outline under it.
Double-click a file, or select it and press Enter, to open it in the active
window; Esc goes back to the editor. `«` collapses the pane to a thin strip
and `»` opens it again; `⟳` reads the directories again (expanding a
directory always re-reads it; on a plugin's tab it asks the plugin to
refresh). Drag its edge to resize. It starts collapsed; whether it is open,
its width, the current tab and the closed tabs are kept in
`ConfigDir/projectpane`.

View menu: **Project Pane** (`view_project`, open on the project tab /
collapse). `project_pane_focus` (in no menu) opens it, selects the current
file and moves there. There are no default keys; bind them with
`app.bind`, e.g. `app.bind("Ctrl+Alt+P", "project_pane_focus")`.

The gutter and line numbers are set in **File > Settings > All Settings**, Editor > Gutter
(options `gutter`, `line_numbers`, `fold_gutter`); the commands
`toggle_gutter` and `toggle_line_numbers` are in no menu, for binding to keys.

The **gutter** (off by default) adds a script marks column, a marks column,
change bars for edited lines, a separator and the fold column to the left
edge of every window, and the line numbers when they are on: with the
gutter off there are none (`line_numbers` is kept for when it opens again,
and turning line numbers on opens the gutter). The editor's
context menu has **Hide Gutter** when you right-click on the gutter, and
**Show Gutter** when the gutter is off and you right-click within 20 pixels
of the window's left edge; elsewhere it has neither. Both run
`toggle_gutter`. A right-click on the fold column opens this same menu
(SynEdit's own fold menu is not used; the Folding commands are in the main
menu and, with a block marked, in the context menu).

### Scripting the gutter

`gutter.get()` returns the settings and `gutter.set{...}` changes any of
them: `enabled` (the gutter), `line_numbers`, `marks`, `changes`,
`separator`, `fold`, `script` (the script marks column), `script_width`
(characters), `bg` and `fg` (`"#RRGGBB"` or a colour name; `""` = the title
colours) and `click_command`. `get` also gives `width`, the active window's
gutter width in pixels. `app.option("gutter", on)` is the same as
`enabled`.

Script marks are short texts in the leftmost column, per buffer (every window
on the buffer shows them):

```lua
gutter.mark(12, "E", {fg = "#ff4040", bg = "#401010", hint = "undefined: foo", group = "lint"})
gutter.marks("lint")      -- { {line=12, text="E", fg=, bg=, hint=, group="lint"}, ... }
gutter.unmark(12, "lint") -- -> how many went (no group: any group)
gutter.clear("lint")      -- all of a group; gutter.clear() all
```

Lines are 1-based; an optional `buf` field (or last argument) picks another
buffer. A mark replaces one of the same group on the same line. Marks move
with the text: lines inserted or deleted above move them, deleting a marked
line removes its marks, and a line split at column 1 carries the mark down
with its text (undo does not bring removed marks back). In a large file
marks stay on their line numbers. The column shows up by itself when the
buffer has marks, even with the gutter off (`script = false` hides it).

Resting the mouse on a script mark shows its hint as a tooltip (bookmarks
and problem marks too). Clicking the gutter shows the clicked script mark's
hint on the message line, or runs the command set with `gutter.on_click("name")` (`nil` turns it
off); in it `gutter.clicked()` returns the line and the part clicked
(`script`, `marks`, `line_numbers`, `changes`, `separator`, `fold`).
`gutter.click(line[, part])` acts as a click, for scripts and tests.

### Scripting the project pane

`project.root()`, `project.set_root(dir)`, `project.shown()`,
`project.show([on])` (open, or collapse with `false`), `project.width([px])`,
`project.refresh()`, `project.focus()`, `project.select(path)` → true if
found (its directories open), `project.selected()` → path or nil,
`project.expand(dir[, on])`, `project.items([dir])` → `{ {name, path, dir},
... }` as the pane lists them, `project.show_hidden([on])`, and
`project.open(path)`. Relative paths are under the root. Opening a file from
the pane runs the command `project_open_file`; define a Lua command of that
name to change what happens (`project.target()` is the file, and
`cmd.project_open_file()` does the usual). `app.option("project_pane", on)`
opens or collapses the pane; `app.project_open(path)` is `project.open`.

## Outline

Under the project pane's file tree, the **outline** lists the current file's
symbols (sections, classes, functions, methods...) as a tree, with an icon
per kind and each symbol's line number after its name. It follows the cursor, selecting the symbol you are in, and is
read again shortly after you stop typing. Parsing runs in the background,
so opening or editing a big file never waits for it (`buf.symbols` in a
script parses at once and returns the result). A click shows a symbol in the
editor, and Enter or a double-click goes there. Esc goes back to the editor.
The ▾ / ▴ button (or **View > Symbol Outline**, `view_outline`) collapses
it to its title. Its state and height are kept in `<config dir>/outline`.

**Right-click** the tree for its order: **Sort by Name** lists each file's
symbols by name (any case), and each class's or record's members by name
under it; **Sort by Position in File** (the default) lists them as they come
in the file. Sections such as Pascal's `interface` and `implementation`, and
the project's files, keep their order; what is in them is sorted. The choice
is kept with the outline's state. Commands: `outline_sort_name`,
`outline_sort_line` and `outline_sort` (switches); in Lua,
`outline.sort(["name" | "line"])` sets it and returns it.

Symbols come from the first of three parsers the file's language has:

1. **Tree-sitter**: a real parser, built into otb. The core loads the
   tree-sitter runtime (`libtree-sitter.so`, `tree-sitter.dll` on Windows),
   and each language plugin brings its own grammar library and an outline
   query. Nesting comes from each definition's extent in the syntax tree.
   Every bundled language uses it: C, C++, C#, Java, JavaScript,
   TypeScript / TSX, Go, Rust, PHP, Python, shell, makefiles, Lua and
   Pascal. `app.option("treesitter", false)` turns it off.
2. **Universal ctags**, when the language sets `ctags` and the `ctags`
   program is installed (`app.option("outline_ctags", path)` picks another;
   `""` turns it off). The C-family languages and Python fall back to it.
3. **The language's `symbols` patterns**: regular expressions tried on each
   line. They need nothing installed, and every bundled language has them.

When tags have been generated for the file (see [Tags](#tags)), the outline
also shows the symbols they have and the parser did not find (a C struct's
members, a Go struct's fields). They are all it shows for a file no parser
reads: one with no language, or a large file. Each tag is looked for in the
text as it is now, so unsaved edits do not put it on a wrong line.
`app.option("outline_tags", false)` leaves tags out.

Without the tree-sitter runtime or a language's grammar, the outline quietly
uses the next parser. Problems that need fixing (a bad query, a grammar built
for another runtime version) go to the message pane's Errors tab.

### Tree-sitter grammars

`tools/build-treesitter.sh` fetches the runtime and the grammars at pinned
versions and compiles them (git, make and a C compiler; about 20 seconds):
`libtree-sitter.so` next to the otb binary and
`plugins/<plugin>/grammars/<language>.so`. These are build products and are
not in git. otb finds the runtime in `$OTB_TREESITTER` (a file), next to
the binary (its real location, then the path it was run as),
in `../lib/otb` from there, or as the system's library. On Windows, build
the same files as DLLs with MinGW.

A language names its grammar and outline query in `treesitter`:

```lua
lang.define("nim", {
  files = { "*.nim" },
  treesitter = {
    grammar = "/path/to/grammars/nim",   -- extension optional
    -- entry = "tree_sitter_nim",        -- default: from the file name
    query_file = "/path/to/queries/nim.scm",   -- or query = "..."
  },
})
```

In a plugin, use `ctx.dir .. "/grammars/nim"`. The query marks each
definition as `@definition.<kind>` (the whole node, for its extent) and its
name as `@name` (node names come from the grammar; these are made up):

```scheme
(type_section (type_def name: (_) @name) @definition.type)
(proc_declaration name: (_) @name) @definition.function
```

If one node is matched by two patterns, the earlier pattern wins, so put
specific patterns before general ones. A definition with no `@name` shows
its first line.

Qualified names nest one level per part, using the language's
`scope_separator`: `Point::len` goes under `Point`, and `Obj.sub.deep` under
`Obj`, then `sub` (template arguments such as `Wrap<T>::go` are left out of
the group's name). Such a group merges into a class, struct or other
container of the same name at the same level, so an out-of-line C++ method
or a Pascal method body sits under its class. Its definitions then replace
the container's one-line declarations of the same name. A query can also
name what a definition belongs to with `@scope`: Go's query captures a
method's receiver type that way, so `func (p *Point) Move()` shows under
`type Point`.

`lang.syntax_tree([buf])` returns the buffer's syntax tree
as an S-expression, so you can see the node names to write a query against.
`lang.treesitter()` returns whether the runtime loaded, and from where (or
why not). Pascal sets two more fields: `nested_comments = true` because Free
Pascal's brace comments nest and the grammar's do not, and
`blank_directives = true` so that `{$...}` directives are read as blanks,
because the grammar cannot take them in some places (before a routine's
`var` block). Both keep byte offsets, so line numbers stay right.

### ctags and patterns

```lua
lang.define("nim", {
  files = { "*.nim" },
  symbols = {
    { [[^\s*type\s+(\w+)]], "type" },
    { [[^\s*(?:proc|func|method)\s+(\w+)]], "function" },
  },
  -- ctags = true,             -- use ctags when installed (or "Nim": its parser name)
  -- scope_separator = ".",    -- Foo.bar goes under a Foo group (all parsers)
  -- outline_nesting = "symbols",
})
```

Pattern names are in group 1. With patterns, nesting follows indentation: a
symbol holds the more deeply indented symbols after it, until a line comes
back to its indentation (a Lua `end`, a `}`, the next Python statement).
Set `outline_nesting = "symbols"` where block lines sit at the header's
indentation (Pascal's `var`, `begin`, `private`): then only the symbols'
own indentation counts. A symbol of kind `"section"` (Pascal's
`interface` / `implementation`) holds everything after it. With any parser,
a `function` inside a class becomes a `method`. Kinds with icons: function,
method (constructor, destructor), class (struct, record, interface,
trait, implementation...), section / namespace / module, type, enum,
variable (field, property), constant, macro; anything else gets a plain
one.

Commands: `view_outline`, `outline_focus`, `outline_refresh`
(`outline_goto` is what a click runs). `buf.symbols([id])` returns the
symbols as `{ {name, kind, line, end_line, depth, parent}, ... }` in line
order (`parent` is an index, `end_line` only when known), and which parser
found them (`"tree-sitter"`, `"ctags"`, `"patterns"`, any of these with
`"+tags"` when tags added some, `"tags"` alone, or nil).

## Language servers

otb finds definitions and references across a project through language
servers (LSP). A language names its servers in its definition, and the
bundled plugins set these (the first one installed is used):

| Language | Servers | Project root markers |
|---|---|---|
| Go | `gopls` | go.work, go.mod, .git |
| C, C++ | `clice serve`, then `clangd --background-index` | clice.toml, .clice, compile_commands.json, CMakeLists.txt, compile_flags.txt, .clangd, .git |
| Rust | `rust-analyzer` | Cargo.toml, .git |
| JavaScript, TypeScript, TSX | `typescript-language-server --stdio` | tsconfig.json, jsconfig.json, package.json, .git |
| Python | `pyright-langserver --stdio`, `basedpyright-langserver --stdio`, `pylsp` | pyproject.toml, setup.py, setup.cfg, requirements.txt, .git |
| Shell | `bash-language-server start` | .git |
| Lua | `lua-language-server` | .luarc.json, .git |
| Pascal | `pasls` | .git |
| C#, Java, Swift, Kotlin, PHP, CSS, JSON | `csharp-ls`, `jdtls`, `sourcekit-lsp`, `kotlin-language-server`, `intelephense` / `phpactor`, `vscode-css-language-server`, `vscode-json-language-server` | per language |

[clice](https://github.com/clice-io/clice) finds the
`compile_commands.json` files in the project root and its immediate
subdirectories (such as `build/`) and reads its settings from `clice.toml`
or `.clice/config.toml`; `clice index --workspace .` builds its index ahead
of time if you want. clangd is used when clice is not installed.

**How it runs.** When a file of such a language is opened, otb starts its
server in the background, once per project root: the nearest directory up
from the file holding one of the root markers (else the project pane's
folder, else the file's own). The server indexes the project itself (its
progress shows in the Messages tab; its log in Console). Open files are
kept in sync with it, unsaved edits included, a moment after typing stops.
Nothing waits on a server: a request made while it is still starting runs
when it is ready. `lsp_status` shows the servers, `lsp_restart` stops them
(they start again for the open files), and `app.option("lsp", false)` turns
them off.

**Using it.**

| Command | Brief keys | Does |
|---|---|---|
| `goto_definition` | F12 | go to the definition of the name at the cursor (several: a list to choose from) |
| `goto_options` | Ctrl+click | list where the name at the cursor can lead: what the server can look up, then its [tags](#tags), with the selected tag's file and whole source line below the list; a name without tags goes to its definition |
| `find_references` | Shift+F12 | list every use in the project, in a `*references*` buffer; Ctrl+N / Ctrl+P step through them |
| `go_back` | Alt+Left | return to where the last jump started |
| `go_forward` | Alt+Right | go forward again to where `go_back` left (a new jump clears these) |
| `goto_declaration`, `goto_type_definition`, `goto_implementation` | | as their names say, when the server supports them |
| `symbol_info` | | the name's type and documentation: the first line on the message line, all of it in the Messages tab |

| `next_problem` / `previous_problem` | Ctrl+Alt+N / Ctrl+Alt+P | go to the next / previous [problem](#problems-errors-as-you-type) in this file and say it |
| `problem_list` | Alt+F12 | every problem the servers reported, by file, in `*problems*`; Ctrl+N / Ctrl+P go to each |

A jump lands with its name in fiery orange, which fades over five seconds
back to the colour scheme's own colour (Ctrl+click, `goto_definition` and
the other go-to commands, and the tags fallback). Editing the line ends it.

Ctrl+hover underlines a name that has tags, or any name when the file has a
server, and Ctrl+click lists where it can lead (`goto_options`), on the
first click (also when the window was not focused, and while the server
is still starting: then the request waits for it). With only
one place to go, it goes there at once. Right-click in the editor for a menu that puts the cursor on the
name clicked and offers what that file's server can do, under a line
naming the server and its state (or what to install). The vi keymap uses
Ctrl+] / Ctrl+T, VS Code and Visual Studio F12 / Shift+F12, and JetBrains
Ctrl+B / Alt+F7 / Ctrl+Alt+B / Ctrl+Q.

### Problems: errors as you type

The servers check a file as it is edited and report its problems (LSP
diagnostics), which otb marks in the text:

| Problem | Underline | Gutter |
|---|---|---|
| error | wavy red | **E** |
| warning | wavy amber | **W** |
| information | wavy blue | **i** |
| hint | dotted gray | |

The gutter shows a line's worst problem; resting the mouse on it (or on an
underline) shows a tooltip with the messages, and clicking it says them on
the message line. When the cursor comes onto a line with a problem, the
message line says it ("error: undefined: x  [compiler UndeclaredName]").
The marks move with the text as you type, until the server checks the file
again (a moment after typing stops). Tools > Next Problem (Ctrl+Alt+N) and
Previous Problem (Ctrl+Alt+P) go through the file's problems; Tools > List
Problems (Alt+F12) writes every reported file's problems to `*problems*`,
compiler style, so that Ctrl+N / Ctrl+P walk them like compiler errors.
Tools > Show Problems, or `app.option("problems", false)`, hides them all.

From Lua, `lsp.problems([file])` returns them: a list of `{file, line,
col, end_line, end_col, severity, message, source, code}` (1-based; for an
open file, where its edits have moved them). Some servers hold back part
of their checks while a file has errors: gopls, for one, runs its
analyses (`printf` and the like) only once the file type-checks.

### C and C++ include directories

clangd finds a project's headers from its `compile_commands.json` or
`compile_flags.txt`. For a project with neither, otb gives it include
directories: **Project > C/C++ Include Directories** (`include_dirs`) lists
the current project's, to tick and untick, add to (**Add...**), take off
(**Remove**) or scan again (**Rescan**). OK saves them and restarts clangd
for that project. The project is the root clangd gets: the nearest
directory above the file with `compile_commands.json`,
`compile_flags.txt`, `.clangd` or `.git`.

The first time, the list is every directory under the project that holds
a header (`*.h`, `*.hh`, `*.hpp`, `*.hxx`), hidden ones (`.git`, `.otb`)
left out; it is kept with the project's context (meta key `includes`), one directory a line
(relative to the project, or absolute), and a later start reads it rather
than scanning again. An unticked directory is kept as `-dir`, so Rescan
leaves it off; a removed one comes back on Rescan. clangd gets the ticked
ones as `-I` flags in its `fallbackFlags`, which it uses only for files no
compile database covers.

A large tree has many header directories (the Linux kernel: over 3,000),
and headers of the same name in several of them (`internal.h`) then resolve
to whichever comes first. There, untick all and tick the few that the code
includes from (`include`, `arch/x86/include`), or give clangd a real
`compile_commands.json`.

From Lua, `lsp.include_dirs([root])` returns the project root and its
include directories in use (absolute), scanning and saving them the first
time.


**Configuring.** `lsp` in `lang.define` is a server table or a list of
them; each takes `command`, `args`, `root_markers` (default `.git`),
`language_id` (the LSP language id, when it differs from otb's),
`init_options` and `settings` (any Lua tables, sent as JSON: settings
answer the server's `workspace/configuration` requests), and
`include_dirs`: the `init_options` key that gets the project's include
directories as `-I` flags (`"fallbackFlags"` for clangd; see above). From `init.lua`,
to change an existing language:

```lua
local go = lang.get("go")
go.lsp = { command = "gopls", settings = { gopls = { staticcheck = true } } }
lang.define("go", go)
```

`lsp.status()` returns a line per server, `lsp.restart()` stops them all
and `lsp.wait([ms])` runs the event loop until no server is starting and no
answer is awaited (for scripts). Diagnostics from servers are received but
not shown yet.

### Tags

Tags (made by Universal ctags) need no language server.
**Tools > Generate Tags...** makes them (below) and keeps them with the
directory's context (see [Editing context](#editing-context)).

**Two tools, two sets.** Universal ctags and tree-sitter can both tag a
whole tree. The first time a tree is tagged, the one that has been faster
on this machine goes first (otb times every whole-tree run per tool in the
central `otb.db`, table `tag_runs`, and compares the time per file of the
last ten: this directory's when both tools have tagged it, else every
directory's; ctags when there is no history yet). Editing goes on with
those tags, and then the other tool, when it is installed too, adds its set
in the background (a line in the Messages tab). Each tool keeps its own
generation (`meta.tags_gen_ctags`, `meta.tags_gen_ts`); lookups merge them,
and where both found the same name on the same line of a file,
tree-sitter's tag is used (it knows where the symbol ends). A file tagged
again later by one tool loses its rows in the other's set, so nothing stale
is left. Measured here (2026-12): ctags was 3 to 10 times faster on C trees;
on FreePascal's own sources tree-sitter was faster and found five times the
symbols (ctags does not read `.inc` files as Pascal).

**Tools > Go to Symbol...** (`tag_symbols`, also View > Tags, and Ctrl+T in
the VS Code keymap) goes to any symbol of any tagged file. Type to search;
the list narrows with every key, Up / Down / PgUp / PgDn move in it, Enter
or a double-click goes there and `tag_back` or `go_back` returns. The first
word is looked for in the symbol names (in any case; `Box.Area` and
`Foo::bar` work), more words in the names, scopes and file names, and
`@word` or a word with a slash in the file names only. Exact names come
first, then beginnings; among equals, the current file's. The list shows the
first 500.

The tags used are those of the directories above the current file,
above the directory otb was started in and above the project pane's folder,
and all those otb has generated (remembered in `tagfiles` in the
configuration directory). A `tags` file made outside otb is read too, in a
directory whose database has no tags. A jump finds the symbol's line again if lines have
moved since.

`tag_find` goes to the definition of the word at the cursor, trying the
nearest directory's tags first and then the others; `goto_definition` uses it when
there is no server for a file. Also: `tag_find_again` (the next definition
of the same name), `tag_back`, `tag_prompt` (by name), `tag_list_files`,
`tag_scan_file`, `tag_scan_wildcard`, `tag_scan_project` (a directory tree,
`ctags -R`) and `tag_configure` (the ctags command).

In Lua: `app.tag_search(text[, max])` → `{ {name, kind, file, line,
end_line, scope, signature}, ... }, total`; `app.tag_lookup(name)` → the tags
of exactly that name, as Ctrl+click lists them (`cmd.goto_options()` shows
the list, answered by `{item=n}` in `app.play`); `app.tag_goto(name[, file[,
line]])` → true or false; `app.tag_preview(name[, file[, line]])` → its file
and line, then its whole source line, as below the list; `app.tag_files()` → the databases and tags files
in use. In
`app.play`, the dialog takes `{dialog={find="text"}}` (the first match) or
`name`, `file` and `line`.

**Tools > Generate Tags...** (`tag_regenerate`) generates the tags of a
directory tree; it reads **Re-generate Tags...** once there are some for the
current file or the directory otb was started in. The dialog starts with the
directory otb was started in; type another or browse to it with `...` (a
parent directory, say, to cover a whole project). It reads the files on
disk, so unsaved changes are not in the tags. While it runs (as with the scan
commands) editing is off in every window, and the status bar says `Locked`;
Esc stops it. `tag_scan_file` and `tag_scan_wildcard` replace the tags of the
files they read. The outline shows the new tags at once.

**A whole tree is tagged on several threads.** ctags lists the files it would
tag (`--print-language`, so your ctags excludes and options still apply), the
files are shared out by size, and each thread runs its own ctags on its
share, reads the tags and saves them in a scratch database of its own. When
all are done the shares are copied into the context database as one new
generation, and the old tags are dropped; until then lookups use the old
ones, and stopping leaves them as they were. The status bar says how many
threads it took. Option `tag_threads` (File > Settings > Tags) sets how many:
by default the number of CPU cores; `0` one per CPU core, half that for
tags made in the background, at most 16; `1` a single `ctags -R`. A tree under 200 files gets
one ctags. On a 32-core machine a tree of 39,000 files (1.3 million tags)
went from about 13 s to 3 s.

**File > Settings > Generate Tags for New Directories** (`toggle_auto_tags`, option
`auto_tags`, off by default, remembered in `autotags` in the configuration
directory) generates tags in the background when otb is started in a
directory, or `project.set_root` opens one, that has no tags of its own or
from a directory above. Editing is not locked. The home directory, what holds
it and the file system's root are left alone, and nothing is generated with
the editing context off.

While it is on, otb also **keeps tags up to date**, for directories whose tags
are in their context database (a plain `tags` file is left as it is):

- **Saving a file** re-tags just that file, in the background, about a second
  after the last save (several saves close together make one run).
- **Files changed outside otb** (a `git pull`, a branch switch, another
  editor) are found when otb starts in the directory and when otb's window
  comes back to the front, at most every 30 seconds. otb looks for files
  changed since the tags were last brought up to date (`meta.tags_time`) and
  for files that are gone, and re-tags only those. Hidden directories (`.git`,
  `.otb`, ...) and binary files are skipped. With more than 5,000 changed
  files it generates the whole tree again.

These updates are quiet: nothing locks, the status bar says *Updating
tags...* meanwhile, and a line in the Messages tab says what changed. With
`auto_tags` off, the stored tags change only when you generate or scan them.

**Edited files are always current**, whatever `auto_tags` says. A file open
with unsaved changes is tagged again from its text as it is now (when a
lookup first needs it, and again only after the next change). Going to a
tag, Ctrl+click, the symbol lists and the tags-first searches use those tags
in place of the file's stored ones, so a renamed symbol is found under its
new name and no longer under the old one, and a definition that moved is
found where it is now.

**Saving a file writes its new tags into the context database at once**,
replacing that file's rows, so they last without a re-tag of the tree. A
line in the Messages tab says how many tags and where they came from.
Lookups use the saved file's new tags at once, while the tree's index is
read again on a thread (about a second for a large tree): there is no pause
after a save, and saves made meanwhile are taken in by one more read. If
tags are being generated for the tree at that moment, the file is tagged
again from its text until they are done, as before.

For C and C++ (and C `*.h` headers, read as C++ so classes in headers are
found) a file's tags come from **tree-sitter**: a few milliseconds a file,
with the same names, kinds, lines, ends, scopes and signatures ctags gives.
The rules are `plugins/clike/queries/c-tags.scm` and `cpp-tags.scm`, named
in a language's `treesitter.tags` (see the C plugin). Where a macro hides a
declaration from the grammar, tree-sitter would miss names ctags found in
that file; otb notes those names (from the file as last saved) and uses
ctags for that file whenever one of them is still in its text. Other
languages use ctags on a copy of the text. From Lua,
`app.file_tags(file[, text])` returns `{source, missing, tags}` as otb makes
them.

An otb runs one generation at a time; background ones wait their turn, and
a command that would start another one says which is running instead.
Several otbs generate at the same time when they are in different
directories (each runs its own ctags, so together they may load the CPU
fully); for the same directory, a lock file (in the config folder's `locks`)
lets only one at a time, and the other tries again a little later. ctags'
working files go in the config folder's `tmp`, or for a ctags installed as
a snap in `~/snap/<name>/common/otb-tmp`, where the snap can see them (not
the system's temp folder, which a snap has its own of). **Tools > Stop Generating Tags** (`tag_stop`) stops
it. The old tags stay in use until the new ones are complete. The right end of the
status bar says *Generating tags...* for as long as it takes.

In Lua: `app.regenerate_tags([dir[, background]])` → the number of tags (nil
when stopped), or true at once in the background; `app.generating_tags()` →
the directory being done, or nil; `app.stop_tags()`; and
`app.editing_locked()`; `app.wait_tags([ms])` runs the background jobs
(the other tool's set too) until none are left, for scripts. In the
database, `tags` and `tag_files` hold the rows of each tool's generation
(`meta.tags_gen_<tool>`).

## Message pane

A panel across the bottom, above the status bar, with a tab per view (see
[Views](#views)): Messages, Errors, Console, Find, and the views plugins
add. The
**message line** is the left part of the status bar: it shows the latest
message. A prompt typed on it (Brief's line prompts) opens a line of its own
above the status bar while it waits, then closes. Hovering over a message (or
any other part of the status bar) that is cut off shows all of it;
`ui.status_hint([panel])` returns that text (nil when it all fits).

- **Messages**: everything shown on the message line, with the time. A
  message repeated in a row is counted (`(x3)`); errors start with `!`.
- **Errors**: script errors in full: Lua tracebacks, failed commands,
  plugin and `init.lua` load errors (a plugin that does not load says why). The message line shows only the first
  line of each.
- **Console**: what scripts `print()` (it still goes to stdout too).

The pane collapses to its tab strip (the ▾ / ▴ button, or **View > Message
Pane**, `view_messages`). Clicking a tab opens it. A tab that gets new lines
while you can't see it shows how many, and unseen errors show in red.
**Clear** empties the current tab, and Esc in the pane goes back to the
editor. Every tab can be closed (its `×`) and opened again (see
[Views](#views)); a closed tab still collects lines, and the command that
shows it (`show_errors`...) brings it back. The state, height, current tab
and closed tabs are kept in `<config dir>/messagepane`.

Commands: `view_messages`, `messages_focus`, `show_messages`, `show_errors`,
`show_console`, `messages_clear`. None is bound to a key; use `app.bind`,
e.g. `app.bind("Ctrl+Alt+M", "view_messages")`.

### Scripting the message pane

Tabs are named `"messages"`, `"errors"`, `"console"` and `"find"` (and a
plugin view's id for `messages.tab`); an omitted tab is the current one.
The `view.*` functions ([Views](#views)) work on these tabs too. For `"find"`, `messages.lines` gives the
current search page (its title, then `file:line: text` per match) and
`messages.clear` closes every page; `messages.add` does nothing there. `messages.show([on[, tab]])` (open, optionally on a tab, or
collapse with `false`), `messages.shown()`, `messages.tab([name])` → the
current tab, `messages.add(tab, text)` (console lines get no time),
`messages.lines([tab])` → the tab's lines, `messages.clear([tab])`,
`messages.height([px])` → the open height, `messages.focus()`.
`app.option("message_pane", on)` opens or collapses it.

## Views

The message pane (bottom) and the side pane (left) each hold **views**, a
tab apiece: built-in ones (`messages`, `errors`, `console`, `find` at the
bottom; `project` on the left) and those scripts and plugins define. Every
view can be closed and opened again, by anyone:

- **the mouse**: the `×` on a tab (or a middle click) closes it; a right
  click on the tab strip lists every view of that pane, checked when it has a
  tab, to open or close one. The strip wraps onto more rows when the pane is
  too narrow.
- **commands**: `view_open` (choose any view, closed ones too; View > Open
  View...), `view_close` (choose an open one; in no menu),
  `view_close_current` (the current tab of the pane you are in, else of the
  message pane; bind it to a key). `show_messages`, `show_errors`,
  `show_console`, `view_project` also bring their tab back.
- **Lua**: `view.open(id)`, `view.close(id)`, `view.toggle(id)`.

What is closed (and which tab is current) is kept with each pane's state,
also for a plugin's views while the plugin is not loaded.

A script or plugin view is a **text** view (read-only lines; Enter or a
double click on a line calls `on_activate`) or a **tree** view (items with
children; an item can be `lazy`, its children asked of `on_expand` when it
is first opened). Either can have a right-click menu.

```lua
-- in a plugin's activate(ctx): ctx.view{...} (the plugin owns it);
-- elsewhere view.define{...}
ctx.view{
  id = "docker", title = "Docker", pane = "left", kind = "tree",
  items = {
    { text = "Containers", id = "containers", lazy = true },
    { text = "Images", id = "images", children = { "alpine", "debian" } },
  },
  on_expand = function(item, id)          -- a lazy item's children
    return { { text = "web", id = "c:web", hint = "nginx:latest" } }
  end,
  on_activate = function(item, text, id) ui.message("picked " .. text) end,
  menu = { { "Stop", function(item, id) ui.message("stop " .. item) end } },
  on_refresh = function(id)                -- the ⟳ button (side pane)
    view.set_items(id, { { text = "Containers", id = "containers", lazy = true } })
  end,
  on_open = function(id) end, on_close = function(id) end,
}
```

`view.define(spec)` → id. `spec`: `id` (required; no spaces, commas or
`=`), `title`, `pane` (`"bottom"`, the default, or `"left"`), `kind`
(`"text"`, the default, or `"tree"`), `hint`, `closable` (default true),
`open` (false: defined without a tab), `lines` (text), `items` (tree: each a
string or `{text, id, hint, children, lazy, expanded}`), `menu` (`{ {caption,
fn(item, view)}, ... }`; item: the selected item's id, or the caret line's
text), and the callbacks `on_activate(item, text, view)` (text views:
`(line, text, view)`), `on_expand(item, view)` → children, `on_refresh(view)`,
`on_open(view)`, `on_close(view)`. Defining an id again replaces the view;
a built-in id is refused. Callback errors go to the Errors tab. Scripts'
views go away on `app.reload()` (the plugins make them again).

`view.remove(id)` (a script's view), `view.open(id[, focus])`,
`view.close(id)`, `view.toggle(id)` → shown, `view.is_open(id)` → `open,
shown`, `view.list([pane])` → `{ {id, title, pane, kind, open, shown,
current, closable, owner}, ... }`, `view.current([pane])` → id,
`view.pane(pane[, open])` → open (collapse a pane with `false`),
`view.title(id[, title])`. Text: `view.append(id, text)` (an unseen count
on the tab while it can't be seen), `view.set_lines(id, lines)`,
`view.lines(id)`, `view.clear(id)`. Tree: `view.set_items(id, items[,
item])` (all items, or one item's children), `view.select(id, item)`,
`view.expand(id, item[, on])`, `view.selected(id)` → `item, text` (text
views: `line, text`; `project`: the selected path). `view.append`,
`view.lines` and `view.clear` also work on `messages`, `errors`, `console`
(and `lines`/`clear` on `find`).

## Colours and fonts

**File > Settings > Display > Colors...** (`colors_dialog`) works like Multi-Edit's
colour dialog. The list on the left shows each screen item in its own
colours: normal text, the marked block, search highlights, the gutter,
window titles, and the syntax highlighting colours. Pick an item, then click
a colour in the grid: the **left button sets the text colour, the right
button the background**. The grid marks the item's colours with FG and BG.
**Off** (the default) gives the gutter the text background with a touch of
the text colour, and dimmed text for line numbers; it draws a syntax item
in the normal text colour. **Bold** and **Italic** apply to syntax items.
**Syntax Highlighting On** switches all of it. **Define...** adds a colour
of your own to the custom colours (select an empty slot first to put it
there), and **Remove** clears the selected one.

**Color Templates** are named sets of colours. Choose one from the list to
load it into the dialog. Type a name and click **Save** to keep the dialog's
colours as a template of your own; **Remove** deletes one of yours. The
built-in ones are **Brief Blue** (otb's default: light grey on blue) and
the templates Multi-Edit ships: White Background, Black Background, Blue
Background, Light Blue Background, Green Background, Visual C++ and
Borland C++. The colours are applied when you press OK.

**File > Settings > Display > Fonts...** (`fonts_dialog`) sets four fonts, as
Multi-Edit's font setup does: the editing font, the message pane's, the
project pane's (the file tree and the outline), and the font of dialogs.
Each "..." button opens the system font chooser. **Defaults** puts them all
back (Monospace 11 for the editor, the system's fonts for the rest).

Both dialogs save what you choose: the colours in use, your templates and
custom colours go to `<config dir>/colors.ini`, the fonts to
`<config dir>/fonts.ini`. These are read at start-up before `init.lua`, so
an `app.option` call in `init.lua` still wins.

From a script, the same settings are options: the colours are `fg`, `bg`,
`sel_fg`, `sel_bg`, `find_fg`, `find_bg` (search highlights), `title_fg`,
`title_bg`, `active_title_fg`, `active_title_bg`, `gutter_fg`, `gutter_bg`
(`""` = the title colours) and `syn_<kind>`.
`app.option("color_template", "Black Background")` applies a template and
remembers it. The fonts are `font_name` / `font_size` (the editor) and
`message_font`, `project_font`, `dialog_font` as `"Name size"` strings
(`"DejaVu Sans Mono 10"`; `""` = the default).

## Editing context

otb remembers where you were, in SQLite. Where is your choice, the
`context_store` setting (File > Settings > Files > Where to keep context),
asked once at the first start of 0.0.1.22:

- **local** (the default, and how otb always worked): each directory has a
  hidden `.otb` folder with its own database, `.otb/otb.db`. otb instances
  in different directories never touch the same file. The folder is
  hidden: by its dot on Linux, and on Windows (and WSL on a Windows drive,
  e.g. `/mnt/c`) by the hidden attribute, which otb also sets on a `.otb`
  that was already there (under WSL once per folder, remembered in it, so
  one you unhide stays visible). otb offers to add
  `.otb/` to the project's `.gitignore` or to your global git ignore file
  (`core.excludesFile`, else `~/.config/git/ignore`).
- **central**: one database for all directories, `otb.db` in the config
  folder (`~/.config/OTB/otb.db`; `%LOCALAPPDATA%\OTB\otb.db` on Windows).
  Nothing is written into your directories, and read-only directories get
  context too. Every otb instance shares the file: they read at the same
  time, but writes take turns across all of them, so a big tag generation
  in one instance can make another wait a moment to save.

Either way the database has a `dirs` table with a row per directory, keyed
by its full path with links resolved, and every other table has a `dir`
column: a directory's settings and tags are a sub-tree of its row.
Switching to central moves every `.otb` folder otb knows of into `otb.db`
and deletes it (others when otb first comes to them; a line in the Messages
tab says so). Switching back to local starts new `.otb` folders; what is in
`otb.db` stays there. A `.otb/context.db` from before 0.0.1.22 is brought
into the current form where it is (local) or moved (central).
`app.context_db([dir])` returns the database and the key `dir` is kept
under.

- **The session** belongs to the directory otb was started in. Exiting
  writes it: the open files, the window layout (tiles and their sizes; in
  the MDI mode each window with its tiles, position and state) and what
  every view shows, with its cursor, top line and collapsed folds. Starting
  otb in that directory with no files named brings all of it back. Files
  that are gone are left out. A layout saved in the other window mode is
  not used; the files are still opened. When files are named (`otb
  main.go`), exiting writes the session only if the windows changed (other
  files opened, a split made or moved), so a quick look at one file does
  not wipe the directory's layout. `save_context` always writes it.
  The main window's size, position and maximized state are kept too
  (`session` key `main_window`), and come back whenever otb starts in that
  directory, with or without named files. Exiting also writes them to
  `<config dir>/mainwindow` (even with `--no-context`), which a directory
  without a size of its own starts with.
- **File context** is kept per file in the database of the file's own
  directory, so it follows the file wherever otb is started. It holds the
  cursor and top line, the collapsed folds, the fold regions marked by
  hand, and the fold regex pairs in effect for the file. It is written when
  the buffer is closed and on exit, and read whenever the file is opened.
  The pairs saved for a file come back only if they were set for that
  buffer (`buf.set_fold_patterns`). Otherwise the pattern file decides, so
  edits to it still apply. Collapsed folds come back only if the file is
  unchanged since (same time and size). Marked regions always come back,
  cut to the file's length.
- **A split of one file** is kept with that file: when a window (the Brief
  window area, or one MDI window) holds only views of the file and is
  split, its tiles, their sizes and each view's position are saved. Naming
  the file at start-up rebuilds the split in its window, in either window
  mode. Unsplitting it forgets the layout. A window shared with other files
  leaves what was stored alone.

With the local store, a directory that cannot be written to gets no
context. `otb --no-context`
neither restores nor writes anything, and `app.option("context", false)`
in `init.lua` does the same from the start. `save_context` writes the
context without exiting. Delete `.otb` (local) or the directory's rows
(central) to forget a directory.

The tables (`dirs`, `meta`, `files`, `file_folds`, `file_patterns`,
`file_layout`, `file_views`, `session`, `session_buffers`,
`session_windows`, `session_views`, `tags`, `tag_files`, `tag_runs`) are
plain SQLite,
so other tools can read them. `session_windows.layout` is the tile tree:
`v<n>` is a view (`session_views.id`), `h<ratio>(a,b)` puts a beside b,
and `s<ratio>(a,b)` puts a above b, where `<ratio>` is a's share.
`file_layout.layout` uses the same notation, with views from `file_views`.

## Byte order marks and UTF-16

A byte order mark is never part of the text. A UTF-8 file with a mark opens
without it, and the mark is written back on save. UTF-16 files (little or
big endian, with a mark) are converted to UTF-8 for editing and saved as
UTF-16 again. `buf.info(id).encoding` is `utf-8`, `utf-8-bom`, `utf-16le` or
`utf-16be`, and File > Properties shows it. `buf.set_encoding(id, enc)`
changes how the next save writes the file, e.g. `"utf-8"` drops the mark.
Large files keep a UTF-8 mark the same way. A large UTF-16 file is refused,
because it would have to be converted whole.

## Huge files

Files of `large_file_mb` (default 50) and up open in large-file mode, and
the title shows `[large]`. Nothing is loaded whole:

- On open, one pass over the file builds a line index (one checkpoint every
  1024 lines). A 1.1 GB file with 18 million lines opens in under a second
  and uses about 70 MB of memory.
- The editor holds a window of about `large_window_mb` (default 8) around
  the cursor. The window moves when the cursor nears its edge, and also when
  you jump with Alt+G, Ctrl+PgDn, search or a script. Line numbers in the
  status bar and the Lua API are always absolute.
- Edits are recorded in a piece table: the original file stays read-only,
  and changed text goes to a temp file. Editing cost does not depend on the
  file size.
- Search and translate continue on disk past the window, in both directions.
- Saving streams the document to `<name>.otb-tmp` and then renames it over
  the original, keeping its permissions. A failed save leaves the original
  untouched. Line endings (LF or CRLF) and a missing final newline are kept.

Large files fold over the whole file:

- On open, a background thread reads the file and finds its folds with the
  language's fold pairs and the file's fold rules (as in a normal file;
  matches in comments and strings are skipped). The status bar shows its
  progress; it takes about a second and a half per 100 MB of C. After
  edits it runs again.
  A fold command given before it finishes waits for it.
- Collapsed folds are left out of the window, so a fold can hide millions
  of lines and the window still holds `large_window_mb` of shown text.
  Collapsed folds belong to the buffer: every window on it shows them
  alike.
- The fold column shows [+] on a collapsed fold's first line and [-] on an
  open one's; click it to fold or unfold. The line numbers in the gutter
  are the file's.
- Search finds text in collapsed folds and opens them. Moving into a fold
  (Go To Line, a script) opens it, and so do edits that reach into one: a
  join with the line after a fold (Backspace at its start), Delete at the
  end of a fold's first line, splitting or deleting that line, and a block
  that holds collapsed folds (copy, cut, delete, typing over it).
- The collapsed folds are kept with the file's context, as in a normal
  file, while the file is unchanged.

Large files are coloured as normal files are. Only the window's lines are
coloured, so it costs the same; the lexer state each starts in (inside a
block comment or a string, or not) comes from the fold scan, which keeps
it every 256 lines and after every fold. Until the first scan is done the
window is coloured as if it started in plain code, and after an edit that
opens or closes a comment, the parts of the file outside the window take
their colours from the old states until the next scan.

Undo and redo work across window moves. A mark cannot
span more than one window; if the cursor moves that far, the mark is
removed with a message. A single line longer than the window is shown
truncated, and the hidden rest of it is kept unchanged on save. Alt+R
refuses to read a file larger than the window into a buffer.

## Lua API

Every function is a thin wrapper over the Pascal routine the built-in
commands use. Positions are `(line, col)`, 1-based, in screen columns: tabs
are expanded, and the cursor may sit past the end of a line. Lines are
absolute, also in large files. Text uses `"\n"`. API errors raise normal Lua
errors.

**cmd**: `cmd.<name>()` runs any built-in command (even one a Lua command
replaces), e.g. `cmd.copy()`, `cmd.reformat_paragraph()`.

**ed** (current window): `pos()`, `move_to(line[, col])`, `line_count()`,
`line([n])`, `line_length([n])`, `set_line(n, s)`, `insert(s)`,
`insert_at(l, c, s)`, `text(l1, c1, l2, c2)`, `delete(l1, c1, l2, c2)`,
`delete_lines(l1[, l2])`, `cmd("WordLeft")` (any SynEdit `ec*` command),
`top_line()`, `set_top_line(n)`, `window_lines()`, `insert_mode()`,
`set_insert_mode(b)`, `mark(mode|nil)` (`"inclusive"`, `"noninclusive"`,
`"line"`, `"column"`), `mark_mode()`, `end_marking()`, `has_selection()`,
`selection()` → `text, kind`, `selection_range()`, `block_lines()` → the
block's lines (or the current line), `delete_selection()`,
`search(pat, {backward, regex, case, word, skip})` → `found, len, text`
(text only), `find(text[, backward])` → `found, "definition" or "text"` (as
the Find dialog: a name's definition in this file first, from the tags),
`replace(pat, repl, opts)`, `undo()`, `redo()`, `modified()`, `filename()`,
`tab_width()`, `word_at()`, `scrap()` → `text, kind`, `set_scrap(text[, kind])`,
`paste_text(text[, kind])`, `bookmark(n)` → `buf, line, col`,
`set_bookmark(n[, line, col])` (`false` clears), `push_position()`,
`pop_position()`, `highlight(pattern|nil)`, `ruler([on])`.

Folding (line defaults to the cursor line): `fold([line])` (the fold
around it), `unfold([line])`, `toggle_fold([line])`, `is_folded([line])`,
`fold_all()`, `unfold_all()`, `fold_lines(l1, l2)` (make a fold region and
fold it).

Text operations, on lines `l1..l2` (or the block / current line when
omitted): `indent(l1, l2[, undent])`, `sort_lines(l1, l2[, {col, len,
descending, ignore_case}])`, `convert_tabs(l1, l2[, to_spaces])`,
`center_lines(l1, l2[, margin])`, `comment(l1, l2)`, `align(l1, l2, op)`,
`format_paragraph([line[, "reformat"|"justify"|"unjustify"[, margin]]])` →
next line, `change_case("lower"|"upper"|"proper"|"toggle")` (block or word),
`fill_block(chars)`, `fill_series(start, step[, hex])`.

**buf**: `list()`, `current()`, `info(id)` (`id, name, file, modified,
lines, large, encoding`), `find(name)` (full path, file name in any case, or
displayed name → id or nil), `open(file)`, `new()`, `show(id)`, `close(id)`,
`save([id[, file]])`, `set_filename(id, f)`, `set_modified(id, b)`,
`revert([id])`, `check_files()` (reload what changed on disk, now → how many),
`changed_on_disk([id])`, `text(id)`, `line(id, n)`, `line_count(id)` (read any
buffer, shown or not), `set_encoding(id, enc)`, `with(id, fn, ...)`,
`folds(id)` → `{first, last}` per fold region, `add_fold(id, first, last)`,
`remove_fold(id, line)`, `clear_folds(id)`, `fold_patterns(id)` →
`{begin, end}` per pair, `set_fold_patterns(id, pairs|nil)`

**win**: `split(dir)`, `focus(dir)`, `delete(dir)`, `close()`,
`move_edge(edge, cells)`, `zoom()`, `count()` (tiles), `mode()` /
`set_mode(m)` (`"brief"` or `"mdi"`), `children()` (MDI windows),
`child_state()` → `"normal"`/`"minimized"`/`"maximized"` and the active
window's tile count. Views (windows) have ids: `list()` → `{id, buffer,
active, window}` per view (`window`: the MDI window's number), `current()`,
`buffer(view)`, `activate(view)`, `with(view, fn, ...)`. `new([file[,
dir]])` → the new view's id: a new editing window showing `file` (default
the current buffer), in MDI mode a new MDI window, in Brief mode the active
window split towards `dir` (default `"right"`); the command `window_new`
(in no menu) does the same, asking for the file. `dir` is
`"up"`/`"down"`/`"left"`/`"right"`.

**ui**: `message(s)`, `error(s)`, `beep()`, `prompt(label[, default])` →
string or nil, `getkey([label])` → key name, `choose(title, items[, sel[, footers]])` →
index or nil (`footers`: a string per item, shown below the list), `open_dialog([title[, start[, must_exist]]])`,
`save_dialog([title[, start]])` → file name or nil

**app**: `bind(key, cmd)`, `unbind(key)`, `binding(key)`, `bindings()`
(keys may have a mode, `"normal:Shift+4"`, and be sequences,
`"Ctrl+K Ctrl+C"`), `keymap()`, `keymaps()`, `load_keymap(name)`,
`save_keymap([name])` → file, `reset_keymap(name)`, `mode()`,
`set_mode(m)`,
`define(name, fn|nil)`, `commands()`, `has_builtin(name)`,
`builtin(name)`, `command_help(name)`, `run(cmd)`, `run_key(key)`,
`play{keys...}`, `last_command()`, `last_key()`, `consecutive()`,
`record()`, `recording()`, `playback()`, `get_menu()`, `set_menu(t)`,
`open_menu()`, `search_settings([t])` (pattern, backward, regex, case,
word, translate_pattern, replacement), `option(name[, value])`,
`clipboard([text])`, `calc(expr)`, `convert_case(s, mode)`,
`compile(cmd[, dir])` → exit code, `next_error([forward])`,
`find_in_files(pat[, mask[, dir[, recursive]]])` → count (definitions
first), `replace_in_files(pat, repl[, mask[, dir[, recursive]]])` → count
(the files are opened, not saved), `config_dir()`,
`open_files{paths}`, `files_to_open()`,
`reload()`, `exit()`, `last_error()`, `script_dirs()`, `save_context()` →
`true` or `false, error`, `context_db([dir])` → the context database's path

Options: `font_name`, `font_size`, `tab_width`, `right_margin`,
`line_numbers`, `auto_indent`, `tabs_to_spaces`, `persistent_blocks`,
`fold_gutter`, `gutter`, `project_pane`, `outline`, `treesitter` (tree-sitter for the outline), `outline_ctags` (the ctags program; `""` never uses it), `auto_tags` (generate tags in the background for new directories and keep tags up to date as files change, default off), `tag_threads` (how many ctags tag a whole tree at once; default: the number of CPU cores; 0: one per core, half in the background, at most 16), `outline_tags` (add symbols from tags to the outline, default on), `message_pane`, `context` (editing context on or off), `dialogs` (prompts
as dialogs, default on; see Dialogs), `auto_reload` (files changed outside the editor, default on), `single_instance` (take files from other starts of otb, default on), `large_file_mb`, `large_window_mb`, the colours `bg`, `fg`, `sel_bg`,
`sel_fg`, `find_bg`, `find_fg`, `title_bg`, `title_fg`, `active_title_bg`, `active_title_fg`,
`gutter_bg`, `gutter_fg` (`"#RRGGBB"` or LCL colour names), `color_template`,
the fonts `message_font`, `project_font`, `dialog_font` (see Colours and
fonts), `syntax`, `table_view` (Markdown tables shown lined up, default on),
and `syn_<kind>` per token kind (see Syntax highlighting).

`app.play{ "F3", "Down", {text="abc"}, {prompt="foo"}, {item=2} }` replays
input like a keystroke macro, including answers to prompts and list picks.
`{command="sort_dialog"}` runs a command as the menu would, and
`{dialog={col=3, nocase=true, action="ok"}}` answers the next dialog: the
named fields change, the others keep their values, and `action` is the
button (default: the dialog's default button; `"cancel"` cancels).
`app.menu_command(name)` runs a command as if it was chosen from the menu
(with its dialogs shown), once the current script or command is done.
Running `otb --run file.lua` executes a script at startup, which is handy for
automation and tests. Add `--no-context` so a test neither restores nor
writes a session, and `app.option("dialogs", false)` to answer Brief keys
with `{prompt=...}` (with dialogs on they need `{dialog=...}` entries).
