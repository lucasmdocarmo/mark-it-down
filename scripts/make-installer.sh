#!/bin/bash
# Puts a built app and a link to Applications into a disk image: scripts/make-installer.sh <MarkITDown.app> <new folder>
set -euo pipefail
cd "$(dirname "$0")/.."

[ $# -eq 2 ] || { echo "usage: scripts/make-installer.sh <MarkITDown.app> <new folder>" >&2; exit 2; }
app=$1 place=$2
# Nothing is ever written over or removed.
if [ -e "$place" ] || [ -L "$place" ]; then
    echo "$place is there already" >&2
    exit 1
fi
codesign --verify --deep --strict "$app"

mkdir -p "$place/contents"
ditto "$app" "$place/contents/MarkITDown.app"
ln -s /Applications "$place/contents/Applications"
codesign --verify --deep --strict "$place/contents/MarkITDown.app"
hdiutil create -volname MarkITDown -srcfolder "$place/contents" -fs HFS+ -format ULMO "$place/MarkITDown.dmg"
hdiutil verify "$place/MarkITDown.dmg"
