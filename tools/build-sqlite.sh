#!/usr/bin/env bash
# Compiles the SQLite amalgamation (third_party/sqlite/sqlite3.c) for otb:
#   Linux:   third_party/sqlite/obj/<cpu>-linux/sqlite3.o, linked into otb
#            statically by sqlite3static.pas
#   Windows: sqlite3.dll beside otb.exe (build.cmd runs it from Git Bash or
#            MSYS2, with CC=gcc (64-bit MinGW) or CC=cl (MSVC x64))
#
#   tools/build-sqlite.sh          builds it if missing or older than the source
#   tools/build-sqlite.sh --force  builds it again
#
# Needs a C compiler: cc, gcc or clang (CC=... picks one).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
SRC="$ROOT/third_party/sqlite/sqlite3.c"
CC=${CC:-cc}
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

# SQLite's compile-time options for otb: thread-safe (tags are written from
# a thread), no loadable extensions (otb loads none; no libdl needed), WAL
# commits that wait for the disk only at checkpoints (synchronous=NORMAL)
FLAGS=(-O2 -fPIC -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION
       -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -DSQLITE_DEFAULT_FOREIGN_KEYS=0)

if ! command -v "${CC%% *}" >/dev/null 2>&1; then
  echo "build-sqlite: no C compiler '$CC' (install gcc or clang, or set CC)" >&2
  exit 1
fi
[ -f "$SRC" ] || { echo "build-sqlite: $SRC is missing" >&2; exit 1; }

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    OUT="$ROOT/sqlite3.dll"
    if [ $FORCE = 1 ] || [ ! -f "$OUT" ] || [ "$SRC" -nt "$OUT" ]; then
      echo "build-sqlite: $OUT"
      # shellcheck source=wincc.sh
      . "$ROOT/tools/wincc.sh"
      DEFS=()
      for f in "${FLAGS[@]}"; do
        case "$f" in -D*) DEFS+=(-D "${f#-D}") ;; esac
      done
      win_dll "$OUT" prefix:sqlite3_ "$SRC" -- "${DEFS[@]}"
    fi
    ;;
  *)
    case "$(uname -m)" in
      x86_64|amd64) CPU=x86_64 ;;
      aarch64|arm64) CPU=aarch64 ;;
      *) echo "build-sqlite: no otb target for CPU $(uname -m) (see sqlite3static.pas)" >&2; exit 1 ;;
    esac
    OUT="$ROOT/third_party/sqlite/obj/$CPU-linux/sqlite3.o"
    mkdir -p "$(dirname "$OUT")"
    if [ $FORCE = 1 ] || [ ! -f "$OUT" ] || [ "$SRC" -nt "$OUT" ]; then
      echo "build-sqlite: $OUT"
      $CC "${FLAGS[@]}" -c -o "$OUT" "$SRC"
    fi
    ;;
esac
