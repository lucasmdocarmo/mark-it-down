#!/bin/bash
# Builds and tests everything, stopping at the first failure.
set -euo pipefail
cd "$(dirname "$0")/.."

# Add each new self-test suite here.
suites="boot contents places documents safety diagrams preview finding media sidebar folders tabs window latex"

swift build
# With the Command Line Tools alone, a rebuild of the tests sometimes loses the path to the macros behind @Test.
swift test -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
(cd web && { [ -d node_modules ] || npm ci --ignore-scripts --cache ./.npm-cache; } && npm test)
scripts/build-app.sh
scripts/check-harness.sh
for suite in $suites; do
    # The app exits non-zero when a suite runs no checks, fails one, or hangs.
    build/MarkITDown.app/Contents/MacOS/MarkITDown --self-test "$suite"
done
