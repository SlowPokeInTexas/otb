#!/usr/bin/env bash
# Builds otb as an AppImage: dist/otb-<version>-x86_64.AppImage.
#
#   tools/make-appimage.sh                  build it
#   tools/make-appimage.sh --rebuild-image  make the build container again
#   tools/make-appimage.sh --appdir-only    stop after the AppDir
#
# otb is compiled in a Debian 12 container (tools/appimage/Containerfile),
# so the AppImage runs on systems with glibc 2.36 or newer, not only on one
# as new as the development machine's. The container uses the host's
# fpcupdeluxe tree (FPC 3.2.4 + Lazarus 4.8), mounted at the same path with
# a throwaway overlay, so the host's tree is never written to. The container
# image is made again by itself when the Containerfile changes.
#
# An AppImage is the AppImage runtime (a small static program that mounts
# the rest) followed by the AppDir packed as SquashFS; the container packs
# it, and this script puts the two together. The runtime is the current
# type-2 runtime (github.com/AppImage/type2-runtime), which needs no libfuse2
# on the user's system: $APPIMAGE_RUNTIME, else the copy kept in
# ~/.cache/otb-appimage/, else it is downloaded there once.
#
# Needs: podman (or docker: CONTAINER=docker) and the fpcupdeluxe tree
# ($FPCUP, default ~/fpcupdeluxe). The first run downloads the Debian image
# and its packages, and the runtime.
#
# Output: build/appimage/AppDir (what goes into the image), and the
# AppImage in dist/. Both are git-ignored.
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
cd "$ROOT"

REBUILD=0
APPDIR_ONLY=0
for a in "$@"; do
  case "$a" in
    --rebuild-image) REBUILD=1 ;;
    --appdir-only) APPDIR_ONLY=1 ;;
    -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "make-appimage: unknown option $a (see --help)" >&2; exit 2 ;;
  esac
done

say() { printf '==> %s\n' "$*"; }
die() { printf 'make-appimage: %s\n' "$*" >&2; exit 1; }

CONTAINER=${CONTAINER:-$(command -v podman || command -v docker || true)}
[ -n "$CONTAINER" ] || die "no podman or docker (set CONTAINER)"
FPCUP=${FPCUP:-$HOME/fpcupdeluxe}
[ -x "$FPCUP/lazarus/lazbuild" ] || die "no fpcupdeluxe tree at $FPCUP (set FPCUP)"
# named after the Containerfile's contents: a change makes a new image
IMAGE=otb-appimage-builder:$(sha256sum tools/appimage/Containerfile | cut -c1-12)

VERSION=$(sed -n "s/^OtbVersion = '\(.*\)';$/\1/p" version.inc)
[ -n "$VERSION" ] || die "no version in version.inc"
OTB_GIT=$(git describe --always --dirty 2>/dev/null || true)
say "otb $VERSION${OTB_GIT:+ ($OTB_GIT)}"

# ---------------------------------------------------------------- runtime

RUNTIME_URL=https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64
CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/otb-appimage
RUNTIME=${APPIMAGE_RUNTIME:-$CACHE/runtime-x86_64}
if [ $APPDIR_ONLY = 0 ] && [ ! -f "$RUNTIME" ]; then
  [ -z "${APPIMAGE_RUNTIME:-}" ] || die "no runtime at APPIMAGE_RUNTIME=$APPIMAGE_RUNTIME"
  say "Downloading the AppImage runtime to $RUNTIME"
  mkdir -p "$CACHE"
  curl -fL --retry 3 -o "$RUNTIME.part" "$RUNTIME_URL" || die "could not download $RUNTIME_URL"
  mv "$RUNTIME.part" "$RUNTIME"
fi
if [ $APPDIR_ONLY = 0 ]; then
  [ "$(head -c 4 "$RUNTIME" | od -An -c | tr -d ' ')" = '177ELF' ] ||
    die "$RUNTIME is not a runtime (not an ELF program)"
fi

# ---------------------------------------------------------------- container

if [ $REBUILD = 1 ] || ! "$CONTAINER" image inspect "$IMAGE" >/dev/null 2>&1; then
  say "Making the build container ($IMAGE)"
  "$CONTAINER" build -t "$IMAGE" -f tools/appimage/Containerfile tools/appimage
fi

OUT="$ROOT/build/appimage"
mkdir -p "$OUT"

# the fpcupdeluxe tree: at its own path (its configuration names absolute
# paths), as an overlay (podman's :O) so lazbuild may write without
# changing it; docker has no overlay mounts, so there it is read-only
case "$(basename "$CONTAINER")" in
  podman) FPCMOUNT="$FPCUP:$FPCUP:O" ;;
  *) FPCMOUNT="$FPCUP:$FPCUP:ro" ;;
esac

say "Building in the container"
"$CONTAINER" run --rm \
  -v "$ROOT:/src:ro" \
  -v "$OUT:/out" \
  -v "$FPCMOUNT" \
  -e FPCUP="$FPCUP" \
  -e OTB_GIT="$OTB_GIT" \
  "$IMAGE" bash /src/tools/appimage/build-in-container.sh

[ -x "$OUT/AppDir/AppRun" ] || die "the container made no AppDir"
if [ $APPDIR_ONLY = 1 ]; then
  say "AppDir: $OUT/AppDir (run it with $OUT/AppDir/AppRun)"
  exit 0
fi
[ -f "$OUT/otb.squashfs" ] || die "the container made no payload"

# ---------------------------------------------------------------- AppImage

mkdir -p dist
IMG="dist/otb-$VERSION-x86_64.AppImage"
say "Writing $IMG"
cat "$RUNTIME" "$OUT/otb.squashfs" > "$IMG.part"
chmod 755 "$IMG.part"
mv "$IMG.part" "$IMG"
(cd dist && sha256sum "$(basename "$IMG")" > "$(basename "$IMG").sha256")
say "Done: $IMG ($(du -h "$IMG" | cut -f1)), with $IMG.sha256"
