# Building otb

> **Platform status.** otb is developed and tested on **Linux** (x86_64,
> GTK 2 widgetset; currently Fedora 44 / Nobara). Win32 is a design target,
> and the code has Windows branches for the library names, paths and
> keyboard handling, but **a Windows build has not been tested yet**. See
> [Windows (untested)](#windows-untested) for what is known to be missing.
> macOS has never been tried.

This file covers everything needed to go from a fresh checkout to a running
otb: the compiler used (Free Pascal 3.2.4), [Lazarus](https://sourceforge.net/projects/lazarus/files/Lazarus%20Linux%20x86_64%20RPM/Lazarus%204.8/lazarus-project-4.8-0.x86_64.rpm/download)- an open source IDE designed
to largely mimic Borland Delphi (but cross-platform and without the multi-thousand dollar
professional license cost), the libraries otb loads, the tree-sitter
grammars, the generated source files, and the optional tools: ctags and the
language servers (gopls, clangd and the rest) that the editor drives. The 3.2.4 version
of fpc is a bit of a PITA to get and download; suffice to say you've got to download and
install Lazarus, then use it to build a project called fpcupdeluxe, which can then
be used to build and installed FPC 3.2.4 (which you definitely want if you want
regexs to work correctly). It's late on Wednesday (Dec 2) night and I'll add detailed
documents on that tomorrow.

## "Quick" start (Linux)

Install Lazarus with FPC 3.2.4 and a C compiler
([section 1](#1-compiler-and-lazarus-required)), then:

```sh
./build.sh --install-deps   # installs what is missing (sudo), then builds
./otb                       # runs from the build tree
```

`build.sh` works on Fedora- and Debian-based systems (it reads
`/etc/os-release`). It:

1. checks for the packages otb needs (a C compiler, GTK 2, Lua 5.4, git;
   Universal Ctags optional) and says how to install the missing ones, or
   installs them with `--install-deps`;
2. compiles SQLite into an object file that is linked into otb
   (`tools/build-sqlite.sh`);
3. builds the tree-sitter grammars (`tools/build-treesitter.sh`; skip with
   `--no-treesitter`);
4. builds otb with `lazbuild`: `$LAZBUILD` if set, else fpcupdeluxe's in
   `~/fpcupdeluxe`, else the one on the PATH (`--clean` rebuilds every
   unit). It says which FPC built it, with a warning for FPC 3.2.2.

On Debian it also links Debian's `liblua5.4.so` under the name otb expects
(see [Linking Lua](#2-libraries-otb-uses-at-run-time)), with no system change.
On Windows use `build.cmd` (see [Windows](#windows-untested)).

To install it somewhere else, see [Installing](#5-installing).

## 1. Compiler and Lazarus (required)

| What                 | Version                                                                                   | Notes                                  |
| -------------------- | ----------------------------------------------------------------------------------------- | -------------------------------------- |
| Free Pascal (FPC)    | **3.2.4** recommended; 3.2.2 builds                                                       | see the regex note below               |
| Lazarus (`lazbuild`) | **4.8** recommended; 5.0RC1 (from the Lazarus project's RPMs, with FPC 3.2.2) also builds | only `lazbuild` is needed, not the IDE |
| LCL widgetset        | GTK 2 on Linux, Win32 on Windows                                                          | the project's default                  |
| C compiler           | any recent `cc` / `gcc` / `clang` (MinGW `gcc` on Windows)                                | **required**: it compiles SQLite       |

otb's project file uses only the packages that ship with Lazarus: **LCL**
and **SynEdit**. There are no third-party Lazarus packages to install.

**A C compiler is required.** SQLite is compiled from its C source and
linked into otb ([section 2](#2-libraries-otb-uses-at-run-time)), so every
build needs one, not only the tree-sitter grammars. `tools/build-sqlite.sh`
uses `cc` unless `CC` names another (`CC=clang ./build.sh`). FPC links the
object file itself, so no C library beyond the system's own is needed.

| System          | Install                                                        |
| --------------- | -------------------------------------------------------------- |
| Fedora          | `sudo dnf install gcc` (or `clang`)                            |
| Debian / Ubuntu | `sudo apt install gcc` (or `clang`)                            |
| Windows         | MSYS2's MinGW gcc: `pacman -S mingw-w64-x86_64-gcc`            |

`./build.sh --install-deps` installs gcc when no compiler is found. Without
one, `tools/build-sqlite.sh` stops with *no C compiler 'cc'*, and a plain
`lazbuild` stops at `sqlite3static.pas` with *Can't open object file*
(`third_party/sqlite/obj/<cpu>-linux/sqlite3.o`).

**The regex note.** The language plugins' highlighting patterns use regular
expression look-ahead (`(?=...)`, `(?!...)`), which the `RegExpr` unit only
has in newer FPC sources. Built with the FPC 3.2.2 that distributions ship,
otb compiles and runs, but **most bundled language plugins fail to load**
(no syntax colours for those languages). Build with FPC 3.2.4 for a fully
working editor.

The easiest way to get FPC 3.2.4 + Lazarus 4.8 side by side with the
distribution's packages is **[fpcupdeluxe](https://github.com/LongDirtyAnimAlf/fpcupdeluxe)**:

1. Set the install path to a **new, empty folder of its own**, such as
   `~/fpcupdeluxe`. Never use the folder fpcupdeluxe itself was downloaded
   or built in. fpcupdeluxe puts FPC's sources in a subfolder and manages
   them with git; inside another git checkout, git finds that checkout
   instead, and fpcupdeluxe resets it (`git reset --hard`), discarding its
   local changes.
2. In the **FPC version** list choose **3.2.4**. Not `fixes-3.2`, which is
   the moving branch after 3.2.4, and not `stable`, whose meaning changes
   between fpcupdeluxe releases.
3. In the **Lazarus version** list choose **4.8**.
4. Click **Install/update FPC+Lazarus**.

Then build with that `lazbuild` and its config directory:

```sh
~/fpcupdeluxe/lazarus/lazbuild --pcp=~/fpcupdeluxe/config_lazarus otb.lpi
```

(`--pcp` points at fpcupdeluxe's own Lazarus config, so it does not mix
with a system Lazarus.)

The About box (Help > About) shows which FPC and Lazarus a binary was
built with.

## 2. Libraries otb uses at run time

Universal Ctags is a program otb runs, not a library: see
[section 6](#6-optional-programs-the-editor-uses).

**SQLite is built in.** Its source, the SQLite amalgamation (version
3.54.1, public domain), is in `third_party/sqlite/` with its
[license note](third_party/sqlite/LICENSE.md). `tools/build-sqlite.sh`
compiles it (`build.sh` runs it) to
`third_party/sqlite/obj/<cpu>-linux/sqlite3.o`, and `sqlite3static.pas`
links that into otb. No system SQLite is needed, and a system SQLite upgrade
cannot break otb, but building needs a C compiler
([section 1](#1-compiler-and-lazarus-required)). A plain `lazbuild` needs
that object file first: run `tools/build-sqlite.sh` once (again after
updating the SQLite source; it rebuilds only when the source is newer).

The context databases (each directory's `.otb/otb.db`, or the central
`otb.db` in the config folder: the `context_store` setting) use SQLite's
write-ahead log (`journal_mode=WAL`, `synchronous=NORMAL`): readers never
block the writer, and commits wait for the disk only at checkpoints. Beside
each database are its `otb.db-wal` and `otb.db-shm` files while it is open.
WAL needs a local filesystem; a `.otb` (or a config folder) on a network
share (NFS, SMB) may not work.

| Library             | Required?                                                           | Linux file          | Fedora                               | Debian / Ubuntu            | Windows                                |
| ------------------- | ------------------------------------------------------------------- | ------------------- | ------------------------------------ | -------------------------- | -------------------------------------- |
| Lua 5.4             | **yes** (linked)                                                    | `liblua-5.4.so`     | `lua-libs`                           | `liblua5.4-dev` (see note) | `lua54.dll` beside `otb.exe`           |
| GTK 2               | **yes** (Linux)                                                     | `libgtk-x11-2.0.so` | `gtk2-devel` to build, `gtk2` to run | `libgtk2.0-dev`            | not used                               |
| tree-sitter runtime | no: without it the outline uses ctags or patterns                   | `libtree-sitter.so` | built by `tools/build-treesitter.sh` | same                       | `tree-sitter.dll` (same script, MSYS2) |

**Linking Lua.** `lua54.pas` links against `liblua-5.4.so` by that exact
name. Fedora's `lua-libs` provides it. Debian and Ubuntu name it
`liblua5.4.so` (in `liblua5.4-dev`). `build.sh` handles that by itself:
it links Debian's library under the expected name in `lib/linkshim/` and
passes that folder to the linker. Building another way, if linking fails
with `cannot find -llua-5.4`, add a link system-wide (not tried on Debian
yet):

```sh
sudo ln -s /usr/lib/x86_64-linux-gnu/liblua5.4.so /usr/local/lib/liblua-5.4.so
sudo ldconfig
```

**GTK 2 headers.** Building needs the GTK 2 development package (the
`-dev` / `-devel` one): the linker needs its unversioned `.so` links.

Debian / Ubuntu, all at once (untested; package names as of Debian 12):

```sh
sudo apt install fpc lazarus libgtk2.0-dev liblua5.4-dev gcc git universal-ctags
```

## 3. Tree-sitter grammars (recommended)

The outline's parser is tree-sitter. `tools/build-treesitter.sh` fetches the
runtime and each grammar at a pinned tag (shallow `git clone` from GitHub into
`.ts-build/`) and compiles them:

```sh
tools/build-treesitter.sh          # builds what is missing
tools/build-treesitter.sh --force  # rebuilds everything
```

It needs **bash, git, network access the first time, and a C compiler**
(`cc`, `gcc` or `clang`; `CC=clang tools/build-treesitter.sh` picks one).
It does **not** need Node.js or the tree-sitter CLI: the grammars' generated
C sources are in their repositories.

Output (all git-ignored build products):

- `libtree-sitter.so`: the runtime, next to the `otb` binary
- `plugins/<plugin>/grammars/<lang>.so`: one per grammar: C, C++, C#,
  Java, JavaScript, TypeScript, TSX, Go, Rust, PHP, Python, Bash, Make,
  Lua and Pascal

Without them, otb still builds and runs; the outline falls back to
Universal Ctags, then to each language's regex patterns.

## 4. Generated source files

Some files are generated and checked in, so a normal build does not need
the generators. Regenerate only after changing their sources:

| Generated file     | From                                         | Regenerate with                                             | Needs           |
| ------------------ | -------------------------------------------- | ----------------------------------------------------------- | --------------- |
| `pluginloader.inc` | `pluginloader.lua`                           | `go run tools/lua2inc.go` **or** `python3 tools/lua2inc.py` | Go, or Python 3 |
| `licenses.inc`     | `licenses/`, the pinned tree-sitter versions | `python3 tools/licenses2inc.py`                             | Python 3        |
| `version.inc`      | (itself)                                     | `tools/bump-version.sh [build\|patch\|minor\|major\|show]`  | bash, sed       |

**Version numbers** have four levels, `major.minor.patch.build`. The build
number runs `.0` to `.999`, then the patch level goes up and the build
starts again at `.0`. Building never changes it: run
`tools/bump-version.sh` before a build that should get a new number.

**Build stamp.** The About box shows the build date and the git commit.
The commit comes from the `OTB_GIT` environment variable at compile time;
without it, the About box says "not recorded". To record it:

```sh
OTB_GIT=$(git describe --always --dirty) lazbuild -B otb.lpi
```

## 5. Installing

otb runs from the build tree as it is. To install it for one user under
`~/.local`:

```sh
install -m 755 otb ~/.local/bin/otb
rm -rf ~/.local/bin/plugins && mkdir -p ~/.local/bin/plugins
cp -a plugins/. ~/.local/bin/plugins/          # with their grammars
install -Dm 755 libtree-sitter.so ~/.local/lib/otb/libtree-sitter.so
```

| What                                      | Where                                                             |
| ----------------------------------------- | ----------------------------------------------------------------- |
| the `otb` binary                          | `~/.local/bin/otb`                                                |
| the bundled plugins (with their grammars) | `~/.local/bin/plugins/`                                           |
| `libtree-sitter.so`                       | `~/.local/lib/otb/` (otb looks in `../lib/otb` beside its binary) |

`install` writes a new file and renames it into place, so it works while
otb is running (a plain `cp` fails with "Text file busy").

otb looks for plugins next to the binary (`plugins/`), then in
`../share/otb/plugins`, `../lib/otb/plugins` and `../plugins` relative to
it, then in the directories in `OTB_PLUGINS`, then in the user's config
directory (`~/.config/OTB/plugins`). A system-wide install can therefore use
`/usr/local/bin/otb` with `/usr/local/share/otb/plugins/`. `README.md`
(Help > Contents) and `scripts/` are found the same way: next to the binary,
else in `../share/otb/`.

### An AppImage

```sh
tools/make-appimage.sh      # -> dist/otb-<version>-x86_64.AppImage
```

The AppImage carries otb, the plugins with their grammars, the tree-sitter
runtime, Lua and GTK 2, so it runs on any x86_64 Linux with glibc 2.36 or
newer (Debian 12, Ubuntu 22.04 and later), with or without GTK 2 installed.
X11 (or XWayland), fontconfig, freetype, harfbuzz and libthai come from the
system, as for every AppImage.

It is built in a Debian 12 container (`tools/appimage/Containerfile`): an
AppImage built on a new system needs that system's glibc. The script needs:

- **podman** (or docker: `CONTAINER=docker`). The first run downloads the
  Debian image and its packages.
- **the fpcupdeluxe tree** (`~/fpcupdeluxe`, or `FPCUP=...`), with FPC
  3.2.4. The container uses it where it is, through an overlay that throws
  away anything written, so the tree itself is never changed.
- **network access the first time**, for the AppImage runtime (the small
  program at the front of every AppImage that mounts the rest), from
  [type2-runtime](https://github.com/AppImage/type2-runtime): it is kept in
  `~/.cache/otb-appimage/`, or `APPIMAGE_RUNTIME=/path/to/runtime-x86_64`
  names a copy. This runtime needs no libfuse2 on the user's system.

No appimagetool or appimage-builder is needed: the container packs the
AppDir (SquashFS) and the script puts the runtime in front of it, which is
all an AppImage is. Beside the AppImage it writes its `.sha256`.

`--appdir-only` stops at the AppDir; `build/appimage/AppDir/AppRun`
then runs otb straight from the folder. The container is made
again by itself when the Containerfile changes (`--rebuild-image` forces
it).

`tools/appimage/AppRun` points `LD_LIBRARY_PATH` at the bundled libraries;
otb (`appenv.pas`) gives the programs it starts (ctags, language servers,
shells, Lua's `io.popen`) the environment from before, so they do not load
the image's libraries. The bundled libraries' licenses are in
`usr/share/otb/bundled-licenses/` inside the image.

`./appimage.sh` (in the top folder) runs the same build, and with
`--release` also publishes it: it uploads the AppImage and its `.sha256` to
the GitHub release `v<version>`, making the release if there is none. It
needs `gh`, the tag `v<version>` on the checked-out commit and pushed to
GitHub, and no uncommitted changes, so the release matches its tag.
`--release-only` uploads what is already in `dist/`.

A release, then:

```sh
tools/bump-version.sh                  # e.g. 0.0.1.7
git commit -am "..." && git tag -a v0.0.1.7 -m "otb 0.0.1.7"
git push origin main v0.0.1.7
./appimage.sh --release
```

## 6. Optional programs the editor uses

None of these are needed to **build** otb. Each one turns on a feature at
run time, and otb says so in the Messages pane when it is missing. **Help >
External Programs** shows which are installed and how to install the rest
on the system otb runs on; otb also points out a missing ctags or terminal
at its first start, and a language's missing server the first time a file
of it is opened.

**Universal Ctags** (`ctags`) is the one to install first: it is optional,
but tags are best made with it.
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

`./build.sh` checks for it with the packages it needs (and `--install-deps`
installs it), but the build itself never runs it.

| Program                                                    | Turns on                                                            | Install (Fedora; other systems similar)                                             |
| ---------------------------------------------------------- | ------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| Universal Ctags (`ctags`), see above                       | the best tags (without it tree-sitter makes them, for languages with a grammar), the outline's fallback | `sudo dnf install ctags` (Debian: `universal-ctags`). Exuberant Ctags is not enough |
| `git`                                                      | the `vcs_*` commands (no menu for now), `tools/build-treesitter.sh` | `sudo dnf install git`                                                              |
| a terminal (`$TERMINAL`, `x-terminal-emulator`, konsole, gnome-terminal, ptyxis, xfce4-terminal, kitty, alacritty, foot, wezterm or `xterm`) | the `shell` command | any |

### Syntax colours and error checking, per language

**Syntax colours need nothing external.** The bundled language plugins
(Lua files in `plugins/`) colour C, C++, C#, Java, JavaScript, TypeScript,
Go, Rust, PHP, Pascal, Lua, Python, shell, makefiles and Markdown out of
the box, as long as otb was built with FPC 3.2.4 (Help > About says
"You're okay" when it was; see [the regex note](#1-compiler-and-lazarus-required)).
The tree-sitter grammars (section 3) add the outline's parser, not colours.

**Errors and warnings come from each language's own compiler or checker.**
Run it with **Tools > Execute Compiler** (Alt+F10; `$f` stands for the
current file). Its output goes to the `*compile*` buffer, and **Ctrl+N** /
**Ctrl+P** jump to each error's file, line and column. otb reads the
gcc/clang (`file:line:col`), FPC/Delphi and MSVC formats, plus each
plugin's own patterns (Python tracebacks, `luac`, bash, rustc's `-->`
lines). So the language needs a command-line tool that prints errors in
one of those formats:

| Language               | Install (Fedora; Debian/Ubuntu in brackets where different)                  | Example Execute Compiler command                       |
| ---------------------- | ---------------------------------------------------------------------------- | ------------------------------------------------------ |
| C                      | `sudo dnf install gcc` or `clang`                                            | `gcc -Wall -fsyntax-only $f`                           |
| C++                    | `sudo dnf install gcc-c++` (`g++`) or `clang`                                | `g++ -Wall -fsyntax-only $f`                           |
| Go                     | Go from [go.dev](https://go.dev/dl/) or `sudo dnf install golang`            | `go vet ./...` or `go build ./...`                     |
| Rust                   | [rustup](https://rustup.rs)                                                  | `cargo check`                                          |
| Pascal                 | FPC (any version)                                                            | `fpc -vewn $f` or `lazbuild project.lpi`               |
| Python                 | `python3` (built in); for type errors `pip install mypy` or `ruff`           | `python3 -m py_compile $f`, `ruff check $f`, `mypy $f` |
| JavaScript, TypeScript | Node.js and `npm install -g typescript`                                      | `tsc --noEmit -p .`                                    |
| Java                   | `sudo dnf install java-latest-openjdk-devel` (`default-jdk`)                 | `javac -d /tmp $f`                                     |
| C#                     | .NET SDK: `sudo dnf install dotnet-sdk-8.0`                                  | `dotnet build`                                         |
| PHP                    | `sudo dnf install php-cli`                                                   | `php -l $f`                                            |
| Lua                    | `sudo dnf install lua` (`lua5.4`); `luacheck` for warnings                   | `luac -p $f`, `luacheck --formatter plain $f`          |
| Shell                  | `bash` (built in); `sudo dnf install ShellCheck` (`shellcheck`) for warnings | `bash -n $f`, `shellcheck -f gcc $f`                   |
| Markdown               | `npm install -g markdownlint-cli` (optional)                                 | `markdownlint $f`                                      |

**Errors as you type: language servers.** A language server (next table)
checks the file while you edit it, and otb marks what it reports right in
the text: a wavy red underline for errors, amber for warnings, blue for
information, a dotted gray line for hints, and an **E**, **W** or **i** in
the gutter. Nothing to run: install the language's server and open a file.
See [Problems](README.md#problems-errors-as-you-type) in the README.

### Language servers (go to definition, references, Ctrl+click)

otb starts a language server for each language when a file of it is opened,
once per project root. The first server in each row that is installed on
`PATH` is used:

| Language                                | Server(s), in order of preference                                                                                                                         | How to install                                                                                                                                    |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| Go                                      | `gopls`                                                                                                                                                   | `go install golang.org/x/tools/gopls@latest` (needs Go), or `sudo dnf install gopls`                                                              |
| C, C++                                  | `clice`, then `clangd`                                                                                                                                    | clangd: `sudo dnf install clang-tools-extra` (Debian: `clangd`). clice: release binaries from [clice-io/clice](https://github.com/clice-io/clice) |
| Rust                                    | `rust-analyzer`                                                                                                                                           | `rustup component add rust-analyzer`                                                                                                              |
| JavaScript, TypeScript                  | `typescript-language-server`                                                                                                                              | `npm install -g typescript-language-server typescript`                                                                                            |
| Python                                  | `pyright-langserver`, `basedpyright-langserver`, `pylsp`                                                                                                  | `npm install -g pyright`, or `pip install basedpyright`, or `pip install python-lsp-server`                                                       |
| Shell                                   | `bash-language-server`                                                                                                                                    | `npm install -g bash-language-server`                                                                                                             |
| Lua                                     | `lua-language-server`                                                                                                                                     | a release from [LuaLS](https://github.com/LuaLS/lua-language-server), or your distribution's package if it has one                                |
| Pascal                                  | `pasls`                                                                                                                                                   | build from [genericptr/pascal-language-server](https://github.com/genericptr/pascal-language-server) with `lazbuild`                              |
| C#, Java, Swift, Kotlin, PHP, CSS, JSON | `csharp-ls`, `jdtls`, `sourcekit-lsp`, `kotlin-language-server`, `intelephense` / `phpactor`, `vscode-css-language-server`, `vscode-json-language-server` | each project's own instructions                                                                                                                   |

**C and C++ need a compilation database** for the servers to understand a
project: a `compile_commands.json` in the project root or a subdirectory such
as `build/`. CMake writes one with `-DCMAKE_EXPORT_COMPILE_COMMANDS=ON`; for
Make-based projects, [Bear](https://github.com/rizsotto/Bear) makes one
(`bear -- make`). A simple project can use a `compile_flags.txt` instead.

**Go** needs nothing beyond `gopls` and a `go.mod` (or `go.work`) at the
project root.

The servers, their root markers and how otb uses them are in the README's
[Language servers](README.md#language-servers) section. `lsp_status` shows
what is running, and `app.option("lsp", false)` turns them off.

## Windows

otb builds for 64-bit Windows (x86_64-win64, Win32 widgetset) with
`build.cmd`. It has been built and started on Windows 11; it has had much
less use there than on Linux.

**What to install:**

- **Lazarus 4.8 + FPC 3.2.4**: fpcupdeluxe (as for Linux, install path
  `C:\fpcupdeluxe`), with the **x86_64-win64** cross-compiler added if FPC
  itself is the 32-bit one; or Lazarus for Windows 64-bit (FPC 3.2.2: see
  the regex note above).
- **Git for Windows**: `build.cmd` runs the scripts in `tools\` with its
  bash (never WSL's), and uses its git, curl and tar.
- **A 64-bit C compiler**: Visual Studio (or its Build Tools) with
  *Desktop development with C++*, or MSYS2's MinGW gcc
  (`pacman -S mingw-w64-x86_64-gcc`, its `bin` folder on the PATH).
  `build.cmd` uses a 64-bit gcc from the PATH if there is one (it skips
  the old 32-bit gcc that FPC's installer puts there), else Visual Studio,
  setting up its x64 environment itself. `CC=cl` or `CC=gcc` picks one.
- **For the installer (`build.cmd dist`)**: the **.NET SDK** (`winget
  install Microsoft.DotNet.SDK.10`, or any current one). WiX, which builds
  the `.msi`, is a local .NET tool pinned in `dotnet-tools.json`; the build
  fetches it (`dotnet tool restore`) the first time. It is pinned to WiX 5:
  WiX 7 builds only after its Open Source Maintenance Fee EULA is accepted.

**Building:**

```bat
build.cmd                  rem otb.exe and its DLLs, in the repository
build.cmd clean            rem rebuild every unit (lazbuild -B)
build.cmd dist             rem then dist\otb-<version>-x64.msi (+ .sha256)
build.cmd dist zip         rem and dist\otb-<version>-win64.zip (+ .sha256)
build.cmd no-treesitter    rem skip the grammars
```

It finds `lazbuild.exe` from `LAZBUILD` (with `PCP` for its config
folder), `C:\fpcupdeluxe`, `C:\lazarus` or the PATH, and always targets
x86_64-win64. The compiler's output goes to `lazbuild.log`.

**The DLLs beside `otb.exe`** (all built from source, with the static C
run-time when the compiler is MSVC, so no Visual C++ redistributable is
needed):

| DLL                            | Built by                    | From                                              |
| ------------------------------ | --------------------------- | ------------------------------------------------- |
| `sqlite3.dll`                  | `tools/build-sqlite.sh`     | `third_party/sqlite/` (the same amalgamation)     |
| `lua54.dll`                    | `tools/build-lua.sh`        | Lua 5.4.8 from lua.org (SHA-256 checked), `.lua-build/` |
| `tree-sitter.dll`              | `tools/build-treesitter.sh` | as on Linux                                       |
| `plugins/*/grammars/<lang>.dll`| `tools/build-treesitter.sh` | as on Linux                                       |

`tools/wincc.sh` holds the compiler-specific part (gcc or `cl`); with
`cl` it lists the exports in a `.def` file, since tree-sitter and SQLite
mark none.

**The installer** (`tools/make-windows-dist.sh`, run by `build.cmd dist`;
the WiX source is `tools/otb.wxs`) is what a release ships. It installs
for all users into `C:\Program Files\otb`, laid out like a build tree
(`otb.exe`, its DLLs, `plugins\` with the grammars, `scripts\`,
`licenses\`), adds a Start menu shortcut and puts the folder on the system
PATH, so that `otb` works in a terminal opened afterwards (Windows Terminal:
once all its windows have been closed; terminals already open keep the old
PATH). It also registers `otb.exe` in App Paths, so that Win+R `otb` and
`start otb` find it at once. A newer version replaces an
older one in place; uninstalling (Settings > Apps) removes all of it.
Windows Installer compares only three fields of a version, so otb's
`a.b.c.d` goes in as `a.b.(c*1000+d)`: 0.0.1.16 is 0.0.1016. The installer
is not signed, so SmartScreen may ask before running it.

**The zip** (`build.cmd dist zip`) holds the same files in one folder,
`otb-<version>-win64\`: unzip it anywhere and run `otb.exe`.

In both, `otb.exe` is stripped (fpcupdeluxe's `x86_64-win64-strip`):
about 7 MB instead of 65 MB. Before packing, the script checks that every
`.exe` and `.dll` imports only Windows' own DLLs or ones packed beside it.

- **Not ported:** `tools/bump-version.sh` is a bash script (it works from
  Git Bash). The `shell` command looks for Linux terminals.
- **Config and data:** settings go to the folder FPC's
  `GetAppConfigDir(False)` gives (under `%LOCALAPPDATA%`); the first-launch marker goes to
  `%USERPROFILE%\.otb\welcomed`.

## Checking a build

Start `./otb` and open Help > About. It shows the version, FPC and Lazarus versions,
the widgetset, and the versions of Lua and GTK actually loaded. Open a
`.pas` or `.md` file: colours mean the language plugins loaded. If they did
not, Messages lists the plugin errors (usually the FPC 3.2.2 regex issue
above).

## Troubleshooting

| Symptom                                        | Cause                                     | Fix                                                                                          |
| ---------------------------------------------- | ----------------------------------------- | -------------------------------------------------------------------------------------------- |
| `cannot find -llua-5.4` when linking           | no `liblua-5.4.so` under that name        | install Lua 5.4's library; on Debian add the link [above](#2-libraries-otb-uses-at-run-time) |
| `cannot find -lgtk-x11-2.0` (or gdk, pango...) | GTK 2 development package missing         | `gtk2-devel` / `libgtk2.0-dev`                                                               |
| no syntax colours; plugin errors in Messages   | built with FPC 3.2.2                      | build with FPC 3.2.4 (fpcupdeluxe)                                                           |
| outline uses patterns, not tree-sitter         | `libtree-sitter.so` or grammars not found | run `tools/build-treesitter.sh`; install plugins next to the binary                          |
| `cannot find sqlite3.o` when linking           | SQLite not compiled yet                   | run `tools/build-sqlite.sh` (or `./build.sh`)                                                |
| Ctrl+click finds nothing in C/C++              | no `compile_commands.json`                | generate one (CMake or Bear)                                                                 |
