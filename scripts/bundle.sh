#!/bin/bash
# Builds "Balai.app" with the command line tools only (no Xcode needed).
# Usage: scripts/bundle.sh [--install] [--dmg]
#   --install  copies the app to /Applications
#   --dmg      also builds build/Balai-<version>.dmg (scripts/make-dmg.sh)
#
# Environment (all optional):
#   BALAI_VERSION  CFBundleShortVersionString, e.g. 1.2.0 (default 0.1.0; CI passes the tag)
#   BALAI_BUILD    CFBundleVersion, an increasing integer (default 1; CI passes the run number)
#   BALAI_ARCHS    architectures, e.g. "arm64 x86_64" for a universal app (default: this Mac's)
#   BALAI_SPARKLE_PUBLIC_KEY  Sparkle EdDSA public key (default: contents of sparkle-public-key.txt).
#                Without one the app is built with its updater disabled.
#   BALAI_NO_UPDATES=1  build with the updater disabled even when a key exists (local testing)
#   BALAI_SIGN_IDENTITY  code signing identity, e.g. "Developer ID Application: Jane Doe (TEAMID)" or its
#                SHA-1 from `security find-identity -v -p codesigning`. Default "-": ad-hoc signature.
#                With an identity, everything gets the hardened runtime and a secure timestamp,
#                which notarization requires (scripts/notarize.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${BALAI_VERSION:-0.1.0}"
BUILD="${BALAI_BUILD:-1}"
read -r -a ARCHS <<< "${BALAI_ARCHS:-$(uname -m)}"
PRODUCTS=(balai BalaiApp)
APP="build/Balai.app"
FEED_URL="https://github.com/qdequele/balai/releases/latest/download/appcast.xml"
PUBLIC_KEY="${BALAI_SPARKLE_PUBLIC_KEY:-}"
if [[ -z "$PUBLIC_KEY" && -f sparkle-public-key.txt ]]; then
    PUBLIC_KEY="$(tr -d '[:space:]' < sparkle-public-key.txt)"
fi
if [[ "${BALAI_NO_UPDATES:-}" == "1" ]]; then PUBLIC_KEY=""; fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Build only the shipped products: balai-tests uses @testable import, which needs a debug build.
if [[ ${#ARCHS[@]} -eq 1 && "${ARCHS[0]}" == "$(uname -m)" ]]; then
    for product in "${PRODUCTS[@]}"; do swift build -c release --product "$product"; done
    BIN="$(swift build -c release --show-bin-path)"
    for product in "${PRODUCTS[@]}"; do cp "$BIN/$product" "$APP/Contents/MacOS/"; done
    FRAMEWORK_DIR="$BIN"
else
    # One scratch directory per architecture (they would share an output folder otherwise),
    # then one fat binary per product.
    for arch in "${ARCHS[@]}"; do
        for product in "${PRODUCTS[@]}"; do
            swift build -c release --product "$product" --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch"
        done
    done
    for product in "${PRODUCTS[@]}"; do
        inputs=()
        for arch in "${ARCHS[@]}"; do
            inputs+=("$(swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch" --show-bin-path)/$product")
        done
        lipo -create "${inputs[@]}" -output "$APP/Contents/MacOS/$product"
    done
    # Sparkle's framework is already universal: take it from the first build.
    FRAMEWORK_DIR="$(swift build -c release --triple "${ARCHS[0]}-apple-macosx14.0" --scratch-path ".build/${ARCHS[0]}" --show-bin-path)"
fi

# Sparkle (auto-updates). The app finds it through its @executable_path/../Frameworks rpath.
mkdir -p "$APP/Contents/Frameworks"
ditto "$FRAMEWORK_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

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
    <key>CFBundleName</key><string>Balai</string>
    <key>CFBundleDisplayName</key><string>Balai</string>
    <key>CFBundleIdentifier</key><string>com.qdequele.balai</string>
    <key>CFBundleExecutable</key><string>BalaiApp</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>SUFeedURL</key><string>${FEED_URL}</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
${PUBLIC_KEY:+    <key>SUPublicEDKey</key><string>${PUBLIC_KEY}</string>}
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# macOS picks the look of the controls (Liquid Glass since macOS 26) from the SDK version recorded in the
# executable. Some toolchains record the deployment target there instead when building with SwiftPM, and the app
# then gets the previous look. Record the real SDK version; binaries that already have it are left alone.
SDK_VERSION="$(xcrun --show-sdk-version 2>/dev/null || true)"
APP_BIN="$APP/Contents/MacOS/BalaiApp"
if [ -n "$SDK_VERSION" ] && xcrun --find vtool >/dev/null 2>&1; then
    RECORDED="$(xcrun vtool -show-build "$APP_BIN" | awk '$1 == "sdk" { print $2; exit }')"
    if [ "${RECORDED%%.*}" -lt "${SDK_VERSION%%.*}" ] 2>/dev/null; then
        xcrun vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$APP_BIN.tmp" "$APP_BIN" 2>/dev/null
        mv "$APP_BIN.tmp" "$APP_BIN"
        chmod +x "$APP_BIN"
    fi
fi

# Installs from when the command was `rtc` have links, MCP registrations and a daily job pointing at
# Contents/MacOS/rtc: keep that path working.
ln -s balai "$APP/Contents/MacOS/rtc"

# Signatures, inside out: Sparkle's helpers, the framework, the CLI, then the app.
IDENTITY="${BALAI_SIGN_IDENTITY:--}"
SIGN=(codesign --force --sign "$IDENTITY")
# The hardened runtime only lets a process load code signed by the same team. An ad-hoc signature has
# no team, so with one the app itself must stay without it or it could not load Sparkle.
RUNTIME=()
if [[ "$IDENTITY" != "-" ]]; then
    SIGN+=(--timestamp)
    RUNTIME=(-o runtime)
fi
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
"${SIGN[@]}" -o runtime "$SPARKLE/XPCServices/Installer.xpc"
"${SIGN[@]}" -o runtime --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
"${SIGN[@]}" -o runtime "$SPARKLE/Autoupdate"
"${SIGN[@]}" -o runtime "$SPARKLE/Updater.app"
"${SIGN[@]}" ${RUNTIME[@]+"${RUNTIME[@]}"} "$APP/Contents/Frameworks/Sparkle.framework"
"${SIGN[@]}" ${RUNTIME[@]+"${RUNTIME[@]}"} --identifier com.qdequele.balai.cli "$APP/Contents/MacOS/balai"
"${SIGN[@]}" ${RUNTIME[@]+"${RUNTIME[@]}"} "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION, build $BUILD, ${ARCHS[*]}, $([[ "$IDENTITY" == "-" ]] && echo "ad-hoc signature" || echo "signed by $IDENTITY"), updates $([[ -n "$PUBLIC_KEY" ]] && echo on || echo "off: no Sparkle public key"))"

for arg in "$@"; do
    case "$arg" in
        --install)
            rm -rf "/Applications/Balai.app"
            cp -R "$APP" /Applications/
            echo "Installed to /Applications" ;;
        --dmg)
            BALAI_VERSION="$VERSION" scripts/make-dmg.sh ;;
    esac
done
