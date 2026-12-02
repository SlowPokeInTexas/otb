#!/usr/bin/env bash
# Raises otb's four-level version in version.inc (major.minor.patch.build)
# and prints the new one.
#   tools/bump-version.sh          build + 1; after .999 the patch goes up and
#                                  the build starts again at .0
#   tools/bump-version.sh patch    patch + 1, build .0
#   tools/bump-version.sh minor    minor + 1, patch and build 0
#   tools/bump-version.sh major    major + 1, the rest 0
#   tools/bump-version.sh show     prints the version, changes nothing
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
F=version.inc
V=$(sed -n "s/^OtbVersion = '\([0-9]*\.[0-9]*\.[0-9]*\.[0-9]*\)';$/\1/p" "$F")
if [ -z "$V" ]; then
  echo "bump-version: no OtbVersion = 'a.b.c.d'; line in $F" >&2
  exit 1
fi
IFS=. read -r MA MI PA BU <<<"$V"
case "${1:-build}" in
  build)
    BU=$((BU + 1))
    if [ "$BU" -gt 999 ]; then BU=0; PA=$((PA + 1)); fi ;;
  patch) PA=$((PA + 1)); BU=0 ;;
  minor) MI=$((MI + 1)); PA=0; BU=0 ;;
  major) MA=$((MA + 1)); MI=0; PA=0; BU=0 ;;
  show) echo "$V"; exit 0 ;;
  *) echo "usage: $0 [build|patch|minor|major|show]" >&2; exit 2 ;;
esac
N="$MA.$MI.$PA.$BU"
sed -i "s/^OtbVersion = '.*';$/OtbVersion = '$N';/" "$F"
echo "$N"
