#!/bin/bash
# Builds "Range ta chambre.app" with the command line tools only (no Xcode needed).
# Usage: scripts/bundle.sh [--install]   (--install copies the app to /Applications)
set -euo pipefail
cd "$(dirname "$0")/.."

# Build only the shipped products: rtc-tests uses @testable import, which needs a debug build.
swift build -c release --product rtc
swift build -c release --product RangeTaChambre
BIN="$(swift build -c release --show-bin-path)"
APP="build/Range ta chambre.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/RangeTaChambre" "$BIN/rtc" "$APP/Contents/MacOS/"

ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Range ta chambre</string>
    <key>CFBundleDisplayName</key><string>Range ta chambre</string>
    <key>CFBundleIdentifier</key><string>app.rangetachambre.mac</string>
    <key>CFBundleExecutable</key><string>RangeTaChambre</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP/Contents/MacOS/rtc"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf "/Applications/Range ta chambre.app"
    cp -R "$APP" /Applications/
    echo "Installed to /Applications"
fi
