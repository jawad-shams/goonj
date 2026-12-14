#!/bin/bash
# Builds Goonj.app (Intel + Apple Silicon) and zips it as dist/Goonj-Mac.zip.
# Needs macOS with Xcode command line tools. Usage: scripts/build_app.sh [version]
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:-0.1.0}"
BUILD="${GITHUB_RUN_NUMBER:-$(date +%Y%m%d%H%M)}"
OUT="dist"
APP="$OUT/Goonj.app"

echo "==> Building release binary (universal)"
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Goonj" "$APP/Contents/MacOS/Goonj"
strip -x "$APP/Contents/MacOS/Goonj" || true
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Support/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ -d Support/AppIcon.iconset ]; then
  iconutil -c icns Support/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> Architectures"
lipo -archs "$APP/Contents/MacOS/Goonj"

echo "==> Signing (ad-hoc, so it runs on Apple Silicon too)"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --verbose "$APP"

echo "==> Zipping"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/Goonj-Mac.zip"

APP_KB=$(du -sk "$APP" | cut -f1)
ZIP_KB=$(du -sk "$OUT/Goonj-Mac.zip" | cut -f1)
echo "App size: ${APP_KB} KB, download size: ${ZIP_KB} KB"
