#!/bin/bash
# Builds and tests with every cache inside the folder, so that nothing else on the disk changes.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo "usage: scripts/dev.sh build | test <filter> | app <place.app>" >&2
    exit 2
}

export TMPDIR="$PWD/build/tmp"
# SwiftPM remakes links in ~/.swiftpm on each run, whatever paths it is given. This moves the home it sees.
export CFFIXED_USER_HOME="$PWD/build/home"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
export npm_config_cache="$PWD/web/.npm-cache"
# npm otherwise asks the registry about newer versions and known faults, which the build needs neither of.
export npm_config_update_notifier=false
export npm_config_audit=false
mkdir -p "$TMPDIR" "$CFFIXED_USER_HOME" "$CLANG_MODULE_CACHE_PATH" "$npm_config_cache"

# Relative, so that the list splits into words even if the folder's own path has a space.
options="--cache-path .build/cache --config-path .build/config --security-path .build/security"

case "${1:-}" in
build)
    swift build $options
    ;;
test)
    [ -n "${2:-}" ] || usage
    # As in check.sh: the Command Line Tools sometimes lose the path to the macros behind @Test.
    swift test $options -Xswiftc -plugin-path -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" \
        --filter "$2"
    ;;
app)
    [ -n "${2:-}" ] || usage
    SWIFT_OPTIONS="$options" scripts/build-app.sh "$2"
    ;;
*)
    usage
    ;;
esac
