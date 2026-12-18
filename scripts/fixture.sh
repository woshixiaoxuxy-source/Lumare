#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
dir=build/LumareTest.app/Contents
mkdir -p "$dir/MacOS"
xcrun swiftc -parse-as-library tests/fixture.swift -o "$dir/MacOS/LumareTest"
cat > "$dir/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.lumare.testpage</string>
<key>CFBundleName</key><string>LumareTest</string>
<key>CFBundleExecutable</key><string>LumareTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --force --sign - build/LumareTest.app
test -f "$1"
open build/LumareTest.app --args "$PWD/$1"
