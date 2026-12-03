#!/usr/bin/env bash
# Rebuilds the AppImage for the version in version.inc, and optionally
# publishes it as a GitHub release.
#
#   ./appimage.sh             build dist/otb-<version>-x86_64.AppImage
#   ./appimage.sh --release   build it, then upload it (and its .sha256) to
#                             the GitHub release v<version>, making the
#                             release when there is none (needs gh, and the
#                             tag v<version> pushed)
#   ./appimage.sh --release-only   upload what is in dist/ without building
#
# The build itself is tools/make-appimage.sh (see BUILDING.md, "An
# AppImage"); extra options go to it (--rebuild-image, --appdir-only).
set -euo pipefail

ROOT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
cd "$ROOT"

RELEASE=0
BUILD=1
PASS=()
for a in "$@"; do
  case "$a" in
    --release) RELEASE=1 ;;
    --release-only) RELEASE=1; BUILD=0 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) PASS+=("$a") ;;
  esac
done

say() { printf '==> %s\n' "$*"; }
die() { printf 'appimage.sh: %s\n' "$*" >&2; exit 1; }

V=$(tools/bump-version.sh show)
TAG="v$V"
IMG="dist/otb-$V-x86_64.AppImage"

if [ $RELEASE = 1 ]; then
  # check before a long build: the release needs the tag, here and on GitHub
  command -v gh >/dev/null || die "no gh (GitHub CLI)"
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null ||
    die "no tag $TAG (tag the commit first: git tag -a $TAG -m \"otb $V\")"
  git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null ||
    die "tag $TAG is not on GitHub yet (git push origin $TAG)"
  [ -z "$(git status --porcelain --untracked-files=no)" ] ||
    die "the working tree has changes: the AppImage would not match $TAG"
  [ "$(git rev-parse HEAD)" = "$(git rev-parse "$TAG^{commit}")" ] ||
    die "HEAD is not $TAG: check out the tagged commit to build its release"
fi

if [ $BUILD = 1 ]; then
  tools/make-appimage.sh "${PASS[@]}"
fi

[ $RELEASE = 1 ] || exit 0
[ -f "$IMG" ] && [ -f "$IMG.sha256" ] || die "no $IMG (and .sha256) to upload"

if gh release view "$TAG" >/dev/null 2>&1; then
  say "Uploading to the release $TAG (replacing files of the same name)"
  gh release upload "$TAG" "$IMG" "$IMG.sha256" --clobber
else
  say "Making the release $TAG"
  gh release create "$TAG" "$IMG" "$IMG.sha256" --verify-tag \
    --title "otb $V" \
    --notes "otb $V for x86_64 Linux (glibc 2.35 or newer: Debian 12, Ubuntu 22.04 and later).

Download \`otb-$V-x86_64.AppImage\`, then:

\`\`\`sh
chmod +x otb-$V-x86_64.AppImage
./otb-$V-x86_64.AppImage
\`\`\`

GTK 2, Lua and the tree-sitter grammars are inside. Optional: Universal Ctags (tags) and language servers (gopls, clangd...)."
fi
say "Done: $(gh release view "$TAG" --json url -q .url)"
