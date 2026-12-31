#!/bin/bash
# Checks that the self-test runner cannot report a pass it did not earn. Needs build/MarkITDown.app.
set -euo pipefail
cd "$(dirname "$0")/.."

failed=0
# expect <suite> <exit status> <name of the last check it must print>
expect() {
    local output status=0
    output=$(build/MarkITDown.app/Contents/MacOS/MarkITDown --self-test "$1") || status=$?
    if [ "$status" = "$2" ] && [[ "$(tail -n 1 <<< "$output")" == *"\"check\":\"$3\""* ]]; then
        echo "ok   $1 exits $status"
    else
        echo "FAIL $1 exited $status, expected $2 and a last check named '$3':"
        echo "$output"
        failed=1
    fi
}

expect harness-close 0 "after close"
expect harness-fail 1 "after close"
expect harness-throw 1 "ran without an error"
expect harness-terminate 1 "ran to the end"
expect harness-exit 1 "ran to the end"
exit $failed
