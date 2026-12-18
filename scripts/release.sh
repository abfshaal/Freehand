#!/bin/zsh
# Builds release/Freehand-<version>.dmg for people who do not want to build from source.
#   SIGN_IDENTITY   "Developer ID Application: Name (TEAMID)". Without it the app is signed ad hoc,
#                   which works on this Mac but makes macOS warn on others.
#   NOTARY_PROFILE  a notarytool keychain profile (xcrun notarytool store-credentials). Needs SIGN_IDENTITY.
#   VERSION         defaults to the latest v* tag, else 0.1.0-<commit>.
#   BUNDLE_ID       defaults to io.github.abfshaal.freehand. Keep it fixed: macOS ties permissions to it.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=${VERSION:-$(git describe --tags --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || echo "0.1.0-$(git rev-parse --short HEAD)")}
BUNDLE_ID=${BUNDLE_ID:-io.github.abfshaal.freehand}
OUT=release; APP=$OUT/Freehand.app; DMG=$OUT/Freehand-$VERSION.dmg

swift build -c release --product Freehand --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Freehand" "$APP/Contents/MacOS/"
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>Freehand</string>
<key>CFBundleDisplayName</key><string>Freehand</string>
<key>CFBundleExecutable</key><string>Freehand</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$(git rev-list --count HEAD)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Freehand listens from when you start a conversation until you end it. Audio is transcribed on this Mac.</string>
<key>NSAppleEventsUsageDescription</key><string>Freehand can run AppleScripts you approve.</string>
</dict></plist>
PLIST

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --entitlements scripts/Freehand.entitlements --sign "$SIGN_IDENTITY" "$APP"
else
  echo "No SIGN_IDENTITY: signing ad hoc. Other Macs will warn before opening it."
  codesign --force --options runtime --entitlements scripts/Freehand.entitlements --sign - --identifier "$BUNDLE_ID" -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
fi
codesign --verify --strict "$APP"

STAGE=$(mktemp -d); cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Freehand" -srcfolder "$STAGE" -ov -format UDZO "$DMG"; rm -rf "$STAGE"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
fi
echo "Built $PWD/$DMG"
