#!/bin/bash
# Puts the Tectonic that the app ships into build/tectonic. What is there already, and right, is used as it is.
set -euo pipefail
cd "$(dirname "$0")/.."

version=0.17.0
name=tectonic-$version-aarch64-apple-darwin.tar.gz
url=https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%40$version/$name
archive_sum=a3f1cac7c5678f01661a92212f58480ae3b0634115d880dbc59e2953ded45667
program_sum=b52b5a730e2b0b33087304f7720f649603953f270a6b1c88bb031e1ae01f7f9c
archive=build/tectonic/$name
program=build/tectonic/$version/tectonic

is() { [ -f "$1" ] && [ "$(shasum -a 256 < "$1" | cut -d ' ' -f 1)" = "$2" ]; }

is "$program" "$program_sum" && exit 0

mkdir -p "build/tectonic/$version"
if [ ! -f "$archive" ]; then
    curl --fail --location --proto =https --output "$archive.part" "$url"
    mv "$archive.part" "$archive"
fi
# Looked at before anything is unpacked.
is "$archive" "$archive_sum" || { echo "$archive is not Tectonic $version: its SHA-256 differs" >&2; exit 1; }
tar -xzf "$archive" -C "build/tectonic/$version" tectonic
is "$program" "$program_sum" || { echo "$program is not the program of that archive" >&2; exit 1; }
