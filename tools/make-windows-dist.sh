#!/usr/bin/env bash
# Packs a built otb for Windows: the installer dist/otb-<version>-x64.msi
# and its .sha256 (the release's download), and with "zip" also
# dist/otb-<version>-win64.zip. build.cmd dist builds, then runs it; it
# packs what is there.
#
#   tools/make-windows-dist.sh          the .msi
#   tools/make-windows-dist.sh zip      the .msi and the .zip
#
# Both hold the same files, laid out like a build tree, which is where otb
# looks for its plugins (the zip in one folder, otb-<version>-win64\; the
# installer in Program Files\otb, see tools/otb.wxs):
#   otb.exe (stripped of debug information), sqlite3.dll, lua54.dll,
#   tree-sitter.dll (and any other .exe or .dll beside otb.exe), plugins\
#   (with grammars\*.dll), scripts\, licenses\, README.md, BUILDING.md
# It stops if a packed .exe or .dll imports a DLL that is neither packed
# nor part of Windows.
#
# Needs: the .NET SDK, for WiX 5 (a local tool, dotnet-tools.json: restored
# here the first time); for the zip, the Windows tar.exe (bsdtar, which
# writes zips; Windows 10 and later); and a strip for x86_64-win64 (STRIP=..., else fpcupdeluxe's
# x86_64-win64-strip, else strip on the PATH; without one, otb.exe keeps
# its debug information and is much larger).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
cd "$ROOT"

say() { printf '==> %s\n' "$*"; }
warn() { printf 'make-windows-dist: warning: %s\n' "$*" >&2; }
die() { printf 'make-windows-dist: %s\n' "$*" >&2; exit 1; }

ZIP_TOO=
for a in "$@"; do
  case "$a" in
    zip) ZIP_TOO=1 ;;
    *) die "unknown option $a (zip)" ;;
  esac
done

VERSION=$(sed -n "s/^OtbVersion = '\(.*\)';\r*$/\1/p" version.inc)
[ -n "$VERSION" ] || die "no version in version.inc"

# a release needs all of these; every other .exe and .dll beside otb.exe
# goes in too
for f in otb.exe sqlite3.dll lua54.dll tree-sitter.dll; do
  [ -f "$f" ] || die "no $f: build first (build.cmd, without no-treesitter)"
done

NAME="otb-$VERSION-win64"
STAGE="$ROOT/build/win64"
APP="$STAGE/$NAME"
rm -rf "$STAGE"
mkdir -p "$APP"

say "Staging $NAME"
cp ./*.exe ./*.dll "$APP/"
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

# Every .exe and .dll in the zip may import only Windows' own DLLs (in
# System32) or DLLs packed beside it, so that it runs on a clean machine
# (no MSVC or MinGW runtime). Uses dumpbin (on the PATH after vcvars64, as
# build.cmd sets up, else found with vswhere); without it, a warning.
DUMPBIN=$(command -v dumpbin 2>/dev/null || true)
if [ -z "$DUMPBIN" ]; then
  VSWHERE="/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe"
  if [ -x "$VSWHERE" ]; then
    VSDIR=$("$VSWHERE" -latest -products '*' -property installationPath | tr -d '\r')
    [ -n "$VSDIR" ] && DUMPBIN=$(find "$(cygpath -u "$VSDIR")/VC/Tools/MSVC" \
      -path '*/bin/Hostx64/x64/dumpbin.exe' 2>/dev/null | sort | tail -1)
  fi
fi
if [ -n "$DUMPBIN" ]; then
  say "Checking the DLLs each binary imports"
  SYS="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32"
  BAD=0
  while IFS= read -r -d '' bin; do
    dir=$(dirname "$bin")
    while IFS= read -r dll; do
      [ -n "$dll" ] || continue
      lower=$(printf '%s' "$dll" | tr 'A-Z' 'a-z')
      case "$lower" in api-ms-win-*|ext-ms-*) continue ;; esac
      [ -n "$(find "$dir" "$APP" -maxdepth 1 -iname "$dll" | head -1)" ] && continue
      [ -n "$(find "$SYS" -maxdepth 1 -iname "$dll" 2>/dev/null | head -1)" ] && continue
      printf 'make-windows-dist: %s needs %s, which is neither packed nor part of Windows\n' \
        "${bin#"$STAGE"/}" "$dll" >&2
      BAD=1
    done < <("$DUMPBIN" -nologo -dependents "$(cygpath -w "$bin")" | tr -d '\r' |
             sed -n 's/^ \{4\}\([^ ].*\.[dD][lL][lL]\)$/\1/p')
  done < <(find "$APP" \( -iname '*.exe' -o -iname '*.dll' \) -print0)
  [ "$BAD" = 0 ] || die "missing DLLs: otb would not run on a clean machine"
else
  warn "no dumpbin: the binaries' DLL imports were not checked"
fi

mkdir -p dist

# ---- the installer ----
# Windows Installer compares three fields of a version: a.b.c.d goes in as
# a.b.(c*1000+d), so that every build is newer than the one before
IFS=. read -r V1 V2 V3 V4 <<< "$VERSION"
MSIBUILD=$((V3 * 1000 + V4))
[ "$MSIBUILD" -le 65535 ] || die "version $VERSION does not fit an MSI version"
MSIVERSION="$V1.$V2.$MSIBUILD"
command -v dotnet >/dev/null || die "no dotnet (the .NET SDK, for WiX)"
dotnet tool restore >/dev/null || die "dotnet tool restore failed (WiX, dotnet-tools.json)"
MSI="dist/otb-$VERSION-x64.msi"
rm -f "$MSI" "$MSI.sha256"
say "Writing $MSI (MSI version $MSIVERSION)"
dotnet tool run wix build -nologo -arch x64 \
  -d Version="$VERSION" -d MsiVersion="$MSIVERSION" \
  -d SourceDir="$(cygpath -w "$APP")" -d Icon="$(cygpath -w "$ROOT/otb.ico")" \
  -o "$(cygpath -w "$ROOT/$MSI")" "$(cygpath -w "$ROOT/tools/otb.wxs")"
rm -f "${MSI%.msi}.wixpdb"
(cd dist && sha256sum "otb-$VERSION-x64.msi" > "otb-$VERSION-x64.msi.sha256")
say "Done: $MSI ($(du -h "$MSI" | cut -f1)), with $MSI.sha256"

# ---- the zip, when asked for ----
if [ -n "$ZIP_TOO" ]; then
  ZIP="dist/$NAME.zip"
  rm -f "$ZIP"
  say "Writing $ZIP"
  # Windows' own tar (bsdtar): -a picks the format from .zip
  WINTAR="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe"
  [ -x "$WINTAR" ] || die "no $WINTAR (Windows 10 or later has it)"
  (cd "$STAGE" && "$WINTAR" -a -c -f "$(cygpath -w "$ROOT/$ZIP")" "$NAME")
  (cd dist && sha256sum "$NAME.zip" > "$NAME.zip.sha256")
  say "Done: $ZIP ($(du -h "$ZIP" | cut -f1)), with $ZIP.sha256"
fi
