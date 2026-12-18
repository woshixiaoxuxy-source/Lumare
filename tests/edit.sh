#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/media-fixtures
if [[ ! -f build/media-fixtures/audible_sine.mp4 ]]; then
    bash tests/media/generate_fixtures.sh
fi
ffmpeg -v error -y -f lavfi -i 'color=red:s=320x180:r=30:d=0.5' \
    -f lavfi -i 'color=green:s=320x180:r=30:d=1' \
    -f lavfi -i 'color=blue:s=320x180:r=30:d=0.5' \
    -filter_complex 'concat=n=3:v=1:a=0' -c:v libx264 build/media-fixtures/edit-colors.mp4
xcrun swiftc -target "$(uname -m)-apple-macosx15" App/MovieEdit.swift App/ExportOptions.swift App/SuperResolution.swift tests/edit.swift -o build/check-edit
build/check-edit
