#!/usr/bin/env bash
# Builds otb on Linux: checks the packages it needs (Fedora- or Debian-based
# systems), compiles SQLite and the tree-sitter grammars, then otb itself.
#
#   ./build.sh                  build (says which packages are missing)
#   ./build.sh --install-deps   install the missing packages first (sudo)
#   ./build.sh --clean          rebuild every unit (lazbuild -B)
#   ./build.sh --no-treesitter  skip the tree-sitter grammars (they need git
#                               and network access the first time)
#
# Lazarus: $LAZBUILD if set; else fpcupdeluxe's in ~/fpcupdeluxe (FPC 3.2.4,
# recommended; see BUILDING.md); else lazbuild on the PATH.
# The result is ./otb, which runs from here (plugins/ and libtree-sitter.so
# beside it). BUILDING.md says how to install it.
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
cd "$ROOT"

INSTALL=0
CLEAN=0
TREESITTER=1
for a in "$@"; do
  case "$a" in
    --install-deps) INSTALL=1 ;;
    --clean) CLEAN=1 ;;
    --no-treesitter) TREESITTER=0 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build.sh: unknown option $a (see --help)" >&2; exit 2 ;;
  esac
done

say() { printf '==> %s\n' "$*"; }
warn() { printf 'build.sh: warning: %s\n' "$*" >&2; }
die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- the system

FAMILY=unknown
if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case " ${ID:-} ${ID_LIKE:-} " in
    *" fedora "*|*" rhel "*|*" centos "*) FAMILY=fedora ;;
    *" debian "*|*" ubuntu "*) FAMILY=debian ;;
  esac
fi
say "System: ${PRETTY_NAME:-unknown} ($FAMILY family)"

# what otb needs to build: a C compiler (SQLite, grammars), GTK 2 and Lua 5.4
# to link against, git for the grammars; ctags is optional (tags)
case "$FAMILY" in
  fedora)
    PKGS=(gcc gtk2-devel lua-libs git)
    OPTIONAL=(ctags)
    have_pkg() { rpm -q "$1" >/dev/null 2>&1; }
    INSTALL_CMD=(sudo dnf install -y)
    ;;
  debian)
    PKGS=(gcc libgtk2.0-dev liblua5.4-dev git)
    OPTIONAL=(universal-ctags)
    have_pkg() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'; }
    INSTALL_CMD=(sudo apt-get install -y)
    ;;
  *)
    PKGS=()
    OPTIONAL=()
    warn "not a Fedora- or Debian-based system: not checking packages. otb needs a C compiler, GTK 2 (development files), Lua 5.4 and git; see BUILDING.md."
    ;;
esac

MISSING=()
for p in "${PKGS[@]}"; do have_pkg "$p" || MISSING+=("$p"); done
MISSING_OPT=()
for p in "${OPTIONAL[@]}"; do have_pkg "$p" || MISSING_OPT+=("$p"); done

if [ ${#MISSING[@]} -gt 0 ] || [ ${#MISSING_OPT[@]} -gt 0 ]; then
  if [ $INSTALL = 1 ]; then
    say "Installing: ${MISSING[*]} ${MISSING_OPT[*]}"
    [ "$FAMILY" = debian ] && sudo apt-get update
    "${INSTALL_CMD[@]}" "${MISSING[@]}" "${MISSING_OPT[@]}"
  else
    [ ${#MISSING_OPT[@]} -gt 0 ] &&
      warn "optional package(s) missing: ${MISSING_OPT[*]} (tag generation needs Universal Ctags)"
    [ ${#MISSING[@]} -gt 0 ] &&
      die "missing package(s): ${MISSING[*]}
  install them with:  ${INSTALL_CMD[*]} ${MISSING[*]}
  or run:             ./build.sh --install-deps"
  fi
fi

# ---------------------------------------------------------------- Lazarus

PCP=()
if [ -n "${LAZBUILD:-}" ]; then
  [ -x "$LAZBUILD" ] || die "LAZBUILD=$LAZBUILD is not a program"
  [ -n "${PCP_DIR:-}" ] && PCP=(--pcp="$PCP_DIR")
elif [ -x "$HOME/fpcupdeluxe/lazarus/lazbuild" ]; then
  LAZBUILD="$HOME/fpcupdeluxe/lazarus/lazbuild"
  PCP=(--pcp="$HOME/fpcupdeluxe/config_lazarus")
elif command -v lazbuild >/dev/null 2>&1; then
  LAZBUILD=$(command -v lazbuild)
else
  die "no lazbuild: install Lazarus (fpcupdeluxe recommended, see BUILDING.md), or set LAZBUILD"
fi
say "Lazarus: $LAZBUILD $("$LAZBUILD" --version 2>/dev/null | tail -1)"

# ---------------------------------------------------------------- the pieces

say "SQLite (linked into otb)"
tools/build-sqlite.sh

if [ $TREESITTER = 1 ]; then
  say "Tree-sitter runtime and grammars"
  if ! tools/build-treesitter.sh; then
    warn "the tree-sitter grammars did not build; otb works without them (the outline uses ctags or patterns)"
  fi
fi

# Debian names the Lua library liblua5.4.so; otb links liblua-5.4.so (as
# Fedora names it): a link under that name in a folder of our own
LIBDIRS=""
if [ "$FAMILY" = debian ] && ! ldconfig -p 2>/dev/null | grep -q 'liblua-5\.4\.so '; then
  LUA=$(ldconfig -p 2>/dev/null | awk '/liblua5\.4\.so /{print $NF; exit}')
  [ -n "$LUA" ] || die "liblua5.4.so not found (install liblua5.4-dev)"
  SHIM="$ROOT/lib/linkshim"
  mkdir -p "$SHIM"
  ln -sf "$LUA" "$SHIM/liblua-5.4.so"
  LIBDIRS="$LIBDIRS -Fl$SHIM"
  say "Lua: linking $LUA as liblua-5.4.so"
fi

# the C compiler's startup files (crtbeginS.o), which the linker wants: FPC's
# configuration names one distribution's gcc folder; this system's may differ
CRT=$("${CC:-cc}" -print-file-name=crtbeginS.o 2>/dev/null || true)
case "$CRT" in /*) LIBDIRS="$LIBDIRS -Fl$(dirname "$CRT")" ;; esac

OPTS=()
[ -n "$LIBDIRS" ] && OPTS+=(--opt="${LIBDIRS# }")

# ---------------------------------------------------------------- otb

say "Building otb"
B=()
[ $CLEAN = 1 ] && B=(-B)
"$LAZBUILD" "${PCP[@]}" "${OPTS[@]}" "${B[@]}" otb.lpi

FPCV=$(grep -a -o -m1 'FPC 3\.[0-9]*\.[0-9]*' otb | head -1 | cut -d' ' -f2)
say "Built ./otb ($(sed -n "s/^OtbVersion = '\(.*\)';$/\1/p" version.inc), FPC ${FPCV:-?})"
case "$FPCV" in
  3.2.2|3.2.0|3.0.*)
    warn "FPC $FPCV's regular expressions have no look-ahead: most language plugins will not load. Build with FPC 3.2.4 (see BUILDING.md)." ;;
esac
echo "Run it with ./otb; Help > About shows how it was built."
