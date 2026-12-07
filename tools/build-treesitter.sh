#!/usr/bin/env bash
# Builds the tree-sitter runtime and the grammars the bundled plugins use.
#
#   tools/build-treesitter.sh          build what is missing
#   tools/build-treesitter.sh --force  build everything again
#
# Sources are fetched (shallow, at the pinned tags below) into .ts-build/.
# Output:
#   libtree-sitter.so                      next to the otb binary (repo root)
#   plugins/<plugin>/grammars/<lang>.so    one per grammar
# Both are build products (git-ignored); BUILDING.md says how to install them.
# Needs bash, git (and network access, the first time) and a C compiler:
# cc, gcc or clang (CC=... picks one). On Windows (Git Bash or MSYS2; build.cmd
# runs it) it builds DLLs, tree-sitter.dll and grammars/<lang>.dll, with
# CC=gcc (64-bit MinGW) or CC=cl (MSVC x64, environment from vcvars64.bat).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
BUILD="$ROOT/.ts-build"
CC=${CC:-cc}
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

case "$(uname -s)" in
  Darwin) EXT=dylib ;;
  MINGW*|MSYS*|CYGWIN*) EXT=dll ;;
  *) EXT=so ;;
esac

RUNTIME_TAG=v0.26.13

# plugin | language file name | repository | tag | grammar subdirectory
GRAMMARS="
clike  | c          | tree-sitter/tree-sitter-c          | v0.24.2 | .
clike  | cpp        | tree-sitter/tree-sitter-cpp        | v0.23.4 | .
clike  | c_sharp    | tree-sitter/tree-sitter-c-sharp    | v0.24.0 | .
clike  | java       | tree-sitter/tree-sitter-java       | v0.23.5 | .
clike  | javascript | tree-sitter/tree-sitter-javascript | v0.25.0 | .
clike  | typescript | tree-sitter/tree-sitter-typescript | v0.23.2 | typescript
clike  | tsx        | tree-sitter/tree-sitter-typescript | v0.23.2 | tsx
clike  | go         | tree-sitter/tree-sitter-go         | v0.25.0 | .
clike  | rust       | tree-sitter/tree-sitter-rust       | v0.24.2 | .
clike  | php        | tree-sitter/tree-sitter-php        | v0.25.2 | php
python | python     | tree-sitter/tree-sitter-python     | v0.25.0 | .
shell  | bash       | tree-sitter/tree-sitter-bash       | v0.25.1 | .
shell  | make       | tree-sitter-grammars/tree-sitter-make | v1.1.1 | .
lua    | lua        | tree-sitter-grammars/tree-sitter-lua  | v0.5.0 | .
pascal | pascal     | Isopod/tree-sitter-pascal          | v0.10.2 | .
"

fetch() {   # repo tag -> prints the checkout directory
  local repo=$1 tag=$2
  local dir="$BUILD/$(echo "$repo" | tr '/' '_')@$tag"
  if [ ! -d "$dir" ]; then
    git -c advice.detachedHead=false clone -q --depth 1 --branch "$tag" "https://github.com/$repo.git" "$dir" >&2
  fi
  echo "$dir"
}

need() {   # program, what it is for
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "build-treesitter: '$1' not found; it is needed $2." >&2
    exit 1
  fi
}
tools_ok() {   # checked only when there is something to build
  need git "to fetch the tree-sitter sources"
  need "${CC%% *}" "to compile them (install gcc or clang, or set CC)"
}

mkdir -p "$BUILD"

# the runtime (on Windows tree-sitter.dll, built by tools/wincc.sh with
# MinGW gcc or MSVC's cl)
if [ $EXT = dll ]; then
  # shellcheck source=wincc.sh
  . "$ROOT/tools/wincc.sh"
  RUNTIME_LIB="$ROOT/tree-sitter.dll"
else
  RUNTIME_LIB="$ROOT/libtree-sitter.$EXT"
fi
if [ $FORCE = 1 ] || [ ! -f "$RUNTIME_LIB" ]; then
  tools_ok
  echo "==> tree-sitter runtime $RUNTIME_TAG"
  SRC=$(fetch tree-sitter/tree-sitter "$RUNTIME_TAG")
  # lib/src/lib.c is the whole runtime in one translation unit
  if [ $EXT = dll ]; then
    win_dll "$RUNTIME_LIB" prefix:ts_ "$SRC/lib/src/lib.c" -- \
      -I "$SRC/lib/include" -I "$SRC/lib/src"
  else
    $CC -O2 -fPIC -shared -std=c11 \
      -I "$SRC/lib/include" -I "$SRC/lib/src" \
      -D_POSIX_C_SOURCE=200112L -D_DEFAULT_SOURCE \
      "$SRC/lib/src/lib.c" -o "$RUNTIME_LIB"
  fi
fi

# the grammars
echo "$GRAMMARS" | while IFS='|' read -r plugin lang repo tag sub; do
  plugin=$(echo $plugin); lang=$(echo $lang); repo=$(echo $repo)
  tag=$(echo $tag); sub=$(echo $sub)
  [ -z "$plugin" ] && continue
  OUT="$ROOT/plugins/$plugin/grammars/$lang.$EXT"
  if [ $FORCE = 0 ] && [ -f "$OUT" ]; then continue; fi
  tools_ok
  echo "==> $lang ($repo $tag)"
  SRC="$(fetch "$repo" "$tag")/$sub/src"
  mkdir -p "$(dirname "$OUT")"
  FILES="$SRC/parser.c"
  [ -f "$SRC/scanner.c" ] && FILES="$FILES $SRC/scanner.c"
  if [ $EXT = dll ]; then
    # shellcheck disable=SC2086
    win_dll "$OUT" prefix:tree_sitter_ $FILES -- -I "$SRC"
  else
    $CC -O2 -fPIC -shared -std=c11 -I "$SRC" $FILES -o "$OUT"
  fi
done
echo "==> tree-sitter ready"
