#!/bin/bash
# Builds the app, signed for this Mac only: build/MarkITDown.app, or the place given as an argument.
set -euo pipefail
cd "$(dirname "$0")/.."

app=${1:-build/MarkITDown.app}
# A place that was asked for is never written over. Looked at first, so that no build is wasted.
if [ $# -gt 0 ] && { [ -e "$app" ] || [ -L "$app" ]; }; then
    echo "$app is there already" >&2
    exit 1
fi

# Before the long build: a wrong file stops it.
scripts/fetch-tectonic.sh

(cd web && { [ -d node_modules ] || npm ci --ignore-scripts --cache ./.npm-cache; } && npm run build)
swift build -c release ${SWIFT_OPTIONS:-}

[ $# -gt 0 ] || rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns Resources/NOTICES.txt Resources/GPL-2.0.txt "$app/Contents/Resources/"
cp -R web/dist "$app/Contents/Resources/web"
cp "$(swift build -c release ${SWIFT_OPTIONS:-} --show-bin-path)/MarkITDown" "$app/Contents/MacOS/"
cp Resources/tectonic-base.txt "$app/Contents/Resources/"
cp -R Resources/Templates "$app/Contents/Resources/Templates"
mkdir -p "$app/Contents/Helpers"
cp build/tectonic/0.17.0/tectonic "$app/Contents/Helpers/"
# What is inside is signed first, then the app around it.
codesign --force --sign - "$app/Contents/Helpers/tectonic"
codesign --force --sign - "$app"
