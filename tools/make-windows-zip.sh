#!/usr/bin/env bash
# Packs a built otb for Windows: dist/otb-<version>-win64.zip and its
# .sha256. build.cmd dist builds, then runs it; it packs what is there.
#
# The zip holds one folder, otb-<version>-win64\, laid out like a build
# tree, which is where otb looks for its plugins:
#   otb.exe (stripped of debug information), sqlite3.dll, lua54.dll,
#   tree-sitter.dll, plugins\ (with grammars\*.dll), scripts\, licenses\,
#   README.md, BUILDING.md
#
# Needs: the Windows tar.exe (bsdtar, which writes zips; Windows 10 and
# later), and a strip for x86_64-win64 (STRIP=..., else fpcupdeluxe's
# x86_64-win64-strip, else strip on the PATH; without one, otb.exe keeps
# its debug information and is much larger).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
cd "$ROOT"

say() { printf '==> %s\n' "$*"; }
warn() { printf 'make-windows-zip: warning: %s\n' "$*" >&2; }
die() { printf 'make-windows-zip: %s\n' "$*" >&2; exit 1; }

VERSION=$(sed -n "s/^OtbVersion = '\(.*\)';\r*$/\1/p" version.inc)
[ -n "$VERSION" ] || die "no version in version.inc"

for f in otb.exe sqlite3.dll lua54.dll; do
  [ -f "$f" ] || die "no $f: build first (build.cmd)"
done
[ -f tree-sitter.dll ] || warn "no tree-sitter.dll: the outline will use ctags or patterns"

NAME="otb-$VERSION-win64"
STAGE="$ROOT/build/win64"
APP="$STAGE/$NAME"
rm -rf "$STAGE"
mkdir -p "$APP"

say "Staging $NAME"
cp otb.exe sqlite3.dll lua54.dll "$APP/"
[ -f tree-sitter.dll ] && cp tree-sitter.dll "$APP/"
# plugins with their grammars, but not the grammars' Linux .so files
cp -r plugins "$APP/plugins"
find "$APP/plugins" \( -name '*.so' -o -name '*.dylib' \) -delete
cp -r scripts licenses "$APP/"
cp README.md BUILDING.md "$APP/"

STRIP=${STRIP:-}
if [ -z "$STRIP" ]; then
  for s in /c/fpcupdeluxe/fpc/bin/*/x86_64-win64-strip.exe \
           "$(command -v x86_64-w64-mingw32-strip 2>/dev/null || true)" \
           "$(command -v strip 2>/dev/null || true)"; do
    [ -n "$s" ] && [ -x "$s" ] && { STRIP=$s; break; }
  done
fi
if [ -n "$STRIP" ]; then
  say "Stripping otb.exe ($STRIP)"
  "$STRIP" "$APP/otb.exe"
else
  warn "no strip for x86_64-win64: otb.exe keeps its debug information"
fi

mkdir -p dist
ZIP="dist/$NAME.zip"
rm -f "$ZIP"
say "Writing $ZIP"
# Windows' own tar (bsdtar): -a picks the format from .zip
WINTAR="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe"
[ -x "$WINTAR" ] || die "no $WINTAR (Windows 10 or later has it)"
(cd "$STAGE" && "$WINTAR" -a -c -f "$(cygpath -w "$ROOT/$ZIP")" "$NAME")
(cd dist && sha256sum "$NAME.zip" > "$NAME.zip.sha256")
say "Done: $ZIP ($(du -h "$ZIP" | cut -f1)), with $ZIP.sha256"
