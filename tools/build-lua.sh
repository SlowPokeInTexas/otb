#!/usr/bin/env bash
# Windows only: builds lua54.dll (Lua 5.4, 64-bit) beside otb.exe from the
# Lua sources, downloaded once from lua.org into .lua-build/ and checked
# against the SHA-256 below. (On Linux otb links the system's Lua.)
#
#   tools/build-lua.sh          build it if missing
#   tools/build-lua.sh --force  build it again
#
# Needs curl, tar and a C compiler: CC=gcc (64-bit MinGW) or CC=cl (MSVC
# x64, environment from vcvars64.bat). build.cmd runs it.
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
CC=${CC:-cc}
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

LUA_VERSION=5.4.8
LUA_SHA256=4f18ddae154e793e46eeab727c59ef1c0c0c2b744e7b94219710d76f530629ae

OUT="$ROOT/lua54.dll"
[ $FORCE = 0 ] && [ -f "$OUT" ] && exit 0

BUILD="$ROOT/.lua-build"
TGZ="$BUILD/lua-$LUA_VERSION.tar.gz"
SRC="$BUILD/lua-$LUA_VERSION/src"
mkdir -p "$BUILD"
if [ ! -f "$TGZ" ]; then
  echo "build-lua: downloading Lua $LUA_VERSION"
  curl -fsSL --retry 3 -o "$TGZ.part" "https://www.lua.org/ftp/lua-$LUA_VERSION.tar.gz"
  mv "$TGZ.part" "$TGZ"
fi
echo "$LUA_SHA256  $TGZ" | sha256sum -c --status ||
  { echo "build-lua: $TGZ does not match its SHA-256; delete it and try again" >&2; exit 1; }
[ -d "$SRC" ] || tar -xzf "$TGZ" -C "$BUILD"

# shellcheck source=wincc.sh
. "$ROOT/tools/wincc.sh"
FILES=()
for f in "$SRC"/*.c; do
  case "$(basename "$f")" in lua.c|luac.c) ;; *) FILES+=("$f") ;; esac
done
echo "build-lua: $OUT"
# LUA_BUILD_AS_DLL marks the API __declspec(dllexport): nothing else to list
win_dll "$OUT" "" "${FILES[@]}" -- -D LUA_BUILD_AS_DLL -D LUA_COMPAT_5_3
