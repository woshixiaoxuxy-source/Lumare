#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d "${TMPDIR:-/tmp}/lumare-export.XXXXXXXX")"
bash tests/media/generate_fixtures.sh "$dir"
ffmpeg -v error -f lavfi -i 'testsrc2=s=1920x1080:r=24:d=0.5' -c:v libx264 -preset ultrafast "$dir/full.mp4"
ffmpeg -v error -f lavfi -i 'testsrc2=s=640x360:r=60:d=1' -f lavfi -i 'sine=d=1' \
    -c:a aac -c:v libx264 -preset ultrafast "$dir/motion.mp4"
ffmpeg -v error -display_rotation:v:0 90 -i "$dir/audible_sine.mp4" -c copy "$dir/portrait.mp4"
ffmpeg -v error -f lavfi -i 'testsrc2=s=2560x1440:r=30:d=0.4' -c:v libx264 -preset ultrafast "$dir/large.mp4"
ffmpeg -v error -f lavfi -i "testsrc2=s=2940x1912:r=30:d=0.3" -c:v libx264 -preset ultrafast "$dir/retina.mp4"
ffmpeg -v error -f lavfi -i "testsrc2=s=3840x2160:r=30:d=0.3" -c:v libx264 -preset ultrafast "$dir/uhd.mp4"
xcrun swiftc -O -target "$(uname -m)-apple-macosx15" App/{MovieEdit,SuperResolution,ExportOptions}.swift tests/export.swift -o "$dir/check"
if [[ ${1:-} == --benchmark ]]; then
    ffmpeg -v error -f lavfi -i 'testsrc2=s=1920x1080:r=60:d=10' \
        -f lavfi -i 'sine=d=10' -c:a aac -c:v h264_videotoolbox -b:v 12M "$dir/benchmark.mp4"
    for round in 1 2 3; do
        echo "第 $round 轮"
        "$dir/check" "$dir" benchmark
    done
    exit 0
fi
"$dir/check" "$dir" audible_sine no_audio_track full portrait large retina uhd motion
