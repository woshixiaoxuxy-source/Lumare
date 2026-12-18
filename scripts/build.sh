#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=15.0
if ! command -v cargo >/dev/null && [[ -x .tools/bin/cargo ]]; then
  export PATH="$PWD/.tools/bin:$PATH"
fi
command -v cargo >/dev/null || { echo '需要先安装 Rust (rustup.rs)' >&2; exit 1; }
export CARGO_TARGET_DIR="$PWD/target"
arch="$(uname -m)"
target="$arch-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
cargo test --locked --offline
cargo build --release --locked --offline
mkdir -p build
if [[ ${1:-} == --test-core ]]; then
  xcrun swiftc -target "$target" -import-objc-header App/Bridge.h tests/bridge.swift \
    -L target/release -llumare -o build/check-bridge
  build/check-bridge
  xcrun swiftc -target "$target" -import-objc-header App/Bridge.h tests/preferences.swift \
    App/Models.swift App/CoreBridge.swift -L target/release -llumare -o build/check-preferences
  build/check-preferences
  xcrun swiftc -target "$target" -import-objc-header App/Bridge.h tests/tracks.swift \
    -L target/release -llumare -o build/check-tracks
  exit 0
fi
app="build/Lumare.app"
# Local signing preference stays outside version control. Never silently
# replace a configured developer identity with an ad-hoc signature.
if [[ -z ${SIGN_IDENTITY:-} && -f .tools/sign-identity ]]; then
  SIGN_IDENTITY="$(cat .tools/sign-identity)"
  [[ -n "$SIGN_IDENTITY" ]] || { echo "本地签名身份为空" >&2; exit 1; }
fi
if [[ -n ${SIGN_IDENTITY:-} && "$SIGN_IDENTITY" != "-" ]]; then
  identities="$(security find-identity -v -p codesigning)"
  grep -Fq -- "$SIGN_IDENTITY" <<<"$identities" || { echo "未找到指定的签名身份，请检查钥匙串。" >&2; exit 1; }
fi
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" build/Lumare.iconset
xcrun swiftc -O -swift-version 5 -target "$target" -import-objc-header App/Bridge.h \
    App/*.swift -L target/release -llumare -o "$contents/MacOS/Lumare"
cp Resources/Info.plist "$contents/Info.plist"
plutil -lint "$contents/Info.plist" Resources/Lumare.entitlements
xcrun swift scripts/icon.swift build/Lumare.iconset
iconutil -c icns build/Lumare.iconset -o "$contents/Resources/Lumare.icns"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" \
  --entitlements Resources/Lumare.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
echo "$PWD/$app"
