#!/bin/bash
set -e
cd "$(dirname "$0")"
swift build -c release
mkdir -p Bildtakt.app/Contents/MacOS
cp .build/release/Bildtakt Bildtakt.app/Contents/MacOS/
cat > Bildtakt.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Bildtakt</string><key>CFBundleIdentifier</key><string>local.bildtakt.app</string><key>CFBundleName</key><string>Bildtakt</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>14.0</string><key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict></dict></plist>
PLIST
mkdir -p Bildtakt.app/Contents/Resources
cp Assets/Bildtakt.icns Bildtakt.app/Contents/Resources/
cp Assets/Shagalov.png Bildtakt.app/Contents/Resources/
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string Bildtakt" Bildtakt.app/Contents/Info.plist
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string 0.3.4" Bildtakt.app/Contents/Info.plist
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string 8" Bildtakt.app/Contents/Info.plist
codesign --force --sign - Bildtakt.app
open Bildtakt.app
