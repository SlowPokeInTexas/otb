#!/usr/bin/env bash
# Runs inside the build container (see tools/make-appimage.sh, which starts
# it): builds otb from a copy of the source and assembles the AppDir.
#
#   /src  the source tree (read-only)
#   /out  the output: /out/src (the copy built), /out/AppDir, and
#         /out/otb.squashfs (the AppDir packed: the AppImage's payload)
# Environment: FPCUP (the fpcupdeluxe tree, mounted at the same path as on
# the host), OTB_GIT (the commit, for the About box).
set -euo pipefail

say() { printf '==> %s\n' "$*"; }
die() { printf 'build-in-container: %s\n' "$*" >&2; exit 1; }

[ -d /src ] && [ -d /out ] || die "run me from tools/make-appimage.sh"
[ -x "$FPCUP/lazarus/lazbuild" ] || die "no lazbuild in $FPCUP"

# ---------------------------------------------------------------- build

say "Copying the source"
rm -rf /out/src /out/AppDir /out/otb.squashfs
mkdir -p /out/src
# the build products and local state stay behind: they are made again here,
# against this system's libraries. .ts-build (the tree-sitter sources) comes
# along, so the grammars need no network access when it is there.
tar -C /src -cf - \
  --exclude=./.git --exclude=./lib --exclude=./otb --exclude=./backup \
  --exclude=./ideas --exclude=./.otb --exclude=./build --exclude=./dist \
  --exclude=./libtree-sitter.so --exclude='./plugins/*/grammars' \
  --exclude=./third_party/sqlite/obj --exclude='*.o' --exclude='*.ppu' \
  --exclude='*.so' --exclude='*.compiled' . |
  tar -C /out/src -xf -
# but the tree-sitter checkouts need their own .o and .so files dropped too
find /out/src/.ts-build -name '*.o' -delete 2>/dev/null || true

cd /out/src
LAZBUILD="$FPCUP/lazarus/lazbuild" PCP_DIR="$FPCUP/config_lazarus" ./build.sh
[ -x otb ] || die "the build made no otb"
FPCV=$(grep -a -o -m1 'FPC 3\.[0-9]*\.[0-9]*' otb | head -1 | cut -d' ' -f2)
[ "$FPCV" = 3.2.4 ] || die "otb was built with FPC ${FPCV:-?}, not 3.2.4"
[ -f libtree-sitter.so ] || die "the tree-sitter runtime did not build"

# ---------------------------------------------------------------- AppDir

APP=/out/AppDir
LIB=$APP/usr/lib
SHARE=$APP/usr/share/otb
say "Assembling $APP"
mkdir -p "$APP/usr/bin" "$LIB/otb" "$SHARE"

install -m 755 otb "$APP/usr/bin/otb"
strip "$APP/usr/bin/otb"
install -m 755 libtree-sitter.so "$LIB/otb/libtree-sitter.so"
cp -a plugins "$SHARE/plugins"
cp -a scripts "$SHARE/scripts"
cp README.md BUILDING.md "$SHARE/"
cp -a licenses "$SHARE/licenses"

install -m 755 tools/appimage/AppRun "$APP/AppRun"
cp otb.desktop "$APP/otb.desktop"
cp otb.svg "$APP/otb.svg"
cp otb.png "$APP/.DirIcon"
mkdir -p "$APP/usr/share/applications" "$APP/usr/share/icons/hicolor/scalable/apps"
cp otb.desktop "$APP/usr/share/applications/"
cp otb.svg "$APP/usr/share/icons/hicolor/scalable/apps/"

# ---------------------------------------------------------------- libraries

# Libraries every desktop Linux has, which must come from the host: the C
# library and loader, the graphics drivers' (GL), the X server's connection
# (libX11, libxcb), and the font stack, which follows the host's fonts and
# configuration. After the AppImage project's excludelist.
EXCLUDE='^(ld-linux.*|linux-vdso.*|libc|libm|libdl|libpthread|librt|libresolv|libutil|libanl|libmvec|libnss_.*|libthread_db|libBrokenLocale|libcidn|libgcc_s|libstdc\+\+|libGL|libGLX|libGLdispatch|libEGL|libOpenGL|libglapi|libdrm|libgbm|libX11|libX11-xcb|libxcb|libICE|libSM|libasound|libfontconfig|libfreetype|libharfbuzz|libthai|libexpat|libz|libcom_err|libgpg-error|libusb-1\.0|libuuid|libp11-kit)\.so'

bundle() {   # the dependencies of each file given -> $LIB
  local f dep name
  for f in "$@"; do
    ldd "$f" | awk '/=> \//{print $3}' | while read -r dep; do
      name=$(basename "$dep")
      [[ $name =~ $EXCLUDE ]] && continue
      [ -e "$LIB/$name" ] || cp -L "$dep" "$LIB/$name"
    done
  done
}

say "Bundling libraries"
bundle "$APP/usr/bin/otb"

# gdk-pixbuf's image loaders (PNG and the like; GTK draws its stock icons
# with them), with a cache whose paths AppRun fills in at start
PBDIR=$(pkg-config --variable=gdk_pixbuf_moduledir gdk-pixbuf-2.0 2>/dev/null || true)
PBQUERY=$(pkg-config --variable=gdk_pixbuf_query_loaders gdk-pixbuf-2.0 2>/dev/null || true)
if [ -n "$PBDIR" ] && [ -d "$PBDIR" ]; then
  mkdir -p "$LIB/gdk-pixbuf-2.0/loaders"
  # not SVG: librsvg would bring a large stack with it
  find "$PBDIR" -name '*.so' ! -name '*svg*' -exec cp -L {} "$LIB/gdk-pixbuf-2.0/loaders/" \;
  if [ -n "$(ls -A "$LIB/gdk-pixbuf-2.0/loaders")" ]; then
    bundle "$LIB"/gdk-pixbuf-2.0/loaders/*.so
    [ -x "$PBQUERY" ] || PBQUERY=$(find /usr/lib -name gdk-pixbuf-query-loaders -type f | head -1)
    "$PBQUERY" "$LIB"/gdk-pixbuf-2.0/loaders/*.so |
      sed "s|$APP|@APPDIR@|g" > "$LIB/gdk-pixbuf-2.0/loaders.cache.in"
  fi
fi

# the GTK 2 pixbuf theme engine (themes made of images need it)
ENG=$(find /usr/lib -path '*gtk-2.0/2.10.0/engines/libpixmap.so' | head -1)
if [ -n "$ENG" ]; then
  mkdir -p "$LIB/gtk-2.0/2.10.0/engines"
  cp -L "$ENG" "$LIB/gtk-2.0/2.10.0/engines/"
fi

# what each bundled library came from, with its license
say "Copying the bundled libraries' licenses"
mkdir -p "$SHARE/bundled-licenses"
for f in "$LIB"/*.so*; do
  real=$(ldconfig -p | awk -v n="$(basename "$f")" '$1==n{print $NF; exit}')
  [ -n "$real" ] || continue
  # dpkg may know the file by its /lib or its /usr/lib path (merged /usr)
  path=$(readlink -f "$real")
  pkg=$( { dpkg -S "$path" || dpkg -S "${path#/usr}"; } 2>/dev/null | head -1 | cut -d: -f1) || true
  [ -n "$pkg" ] || continue
  [ -f "/usr/share/doc/$pkg/copyright" ] &&
    cp "/usr/share/doc/$pkg/copyright" "$SHARE/bundled-licenses/$pkg.copyright"
done

say "AppDir ready: otb $(sed -n "s/^OtbVersion = '\(.*\)';$/\1/p" version.inc), FPC $FPCV, $(ls "$LIB" | grep -c '\.so') libraries bundled"

# ---------------------------------------------------------------- payload

# the AppImage is the runtime (added on the host) followed by this
say "Packing the AppDir"
mksquashfs "$APP" /out/otb.squashfs -all-root -noappend -no-progress \
  -comp zstd -Xcompression-level 19 >/dev/null
say "Payload: $(du -h /out/otb.squashfs | cut -f1)"
