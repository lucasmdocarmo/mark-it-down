#!/bin/bash
# Builds build/MarkITDown.app, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."

(cd web && { [ -d node_modules ] || npm ci --ignore-scripts --cache ./.npm-cache; } && npm run build)
swift build -c release

app=build/MarkITDown.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns Resources/NOTICES.txt "$app/Contents/Resources/"
cp -R web/dist "$app/Contents/Resources/web"
cp "$(swift build -c release --show-bin-path)/MarkITDown" "$app/Contents/MacOS/"
codesign --force --sign - "$app"
