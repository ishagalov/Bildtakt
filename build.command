#!/bin/bash
# Builds Bildtakt.app for this Mac.
#   NO_OPEN=1     build without starting the app
#   UNIVERSAL=1   build for Apple silicon and Intel (needs full Xcode)
set -euo pipefail
cd "$(dirname "$0")"
VERSION="0.4.1"
BUILD="10"
APP="Bildtakt.app"
STAGE=".build/stage/$APP"

ARCHS=()
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

# The old app is replaced only after the new one is complete.
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN/Bildtakt" "$STAGE/Contents/MacOS/"
cp Assets/Bildtakt.icns Assets/Shagalov.png "$STAGE/Contents/Resources/"
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Bildtakt</string>
<key>CFBundleIdentifier</key><string>local.bildtakt.app</string>
<key>CFBundleName</key><string>Bildtakt</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Bildtakt</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSLocalNetworkUsageDescription</key><string>Bildtakt controls Resolume Arena on another computer in your local network.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
plutil -lint "$STAGE/Contents/Info.plist"
codesign --force --sign - "$STAGE"
codesign --verify --strict "$STAGE"
rm -rf "$APP"
mv "$STAGE" "$APP"
echo "Built $APP $VERSION ($BUILD)"

if [ "${NO_OPEN:-0}" != "1" ]; then
  if pgrep -x Bildtakt >/dev/null; then echo "Bildtakt is already running. Quit it, then open the new $APP."; else open "$APP"; fi
fi
