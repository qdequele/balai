#!/bin/bash
# Builds build/Range-ta-chambre-<version>.dmg from build/Range ta chambre.app, with hdiutil only.
# The image holds the app and an Applications link for drag-to-install. No window layout:
# arranging icons needs Finder automation, which does not work headlessly on CI.
# Usage: scripts/make-dmg.sh   (after scripts/bundle.sh; RTC_VERSION overrides the version in the name,
#        RTC_SIGN_IDENTITY signs the image with that identity instead of ad hoc, as in scripts/bundle.sh)
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Range ta chambre.app"
[[ -d "$APP" ]] || { echo "no $APP: run scripts/bundle.sh first" >&2; exit 1; }
VERSION="${RTC_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")}"
OUT="build/Range-ta-chambre-${VERSION}.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/rtc-dmg-stage.XXXXXX")"
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/rtc-dmg-mount.XXXXXX")"
cleanup() {
    hdiutil detach "$MOUNT" -quiet 2>/dev/null || true
    rm -rf "$STAGE" "$MOUNT"
}
trap cleanup EXIT

# ditto keeps the code signature, extended attributes and symlinks inside the bundle.
ditto "$APP" "$STAGE/Range ta chambre.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$OUT"
hdiutil create -quiet -volname "Range ta chambre" -srcfolder "$STAGE" -fs HFS+ \
    -format UDZO -imagekey zlib-level=9 -ov "$OUT"
IDENTITY="${RTC_SIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then
    codesign --force --sign - "$OUT"
else
    codesign --force --sign "$IDENTITY" --timestamp "$OUT"
fi

# Check what was built: image checksum, contents and the app's signature, mounted read-only.
hdiutil verify -quiet "$OUT"
hdiutil attach "$OUT" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" -quiet
[[ -L "$MOUNT/Applications" && "$(readlink "$MOUNT/Applications")" == "/Applications" ]] || { echo "Applications link missing" >&2; exit 1; }
codesign --verify --deep --strict "$MOUNT/Range ta chambre.app"
hdiutil detach "$MOUNT" -quiet

echo "Built $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
