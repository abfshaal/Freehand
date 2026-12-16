#!/bin/zsh
# Builds dist/Freehand.app
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release --product Freehand
BIN=$(swift build -c release --show-bin-path)
APP=dist/Freehand.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Freehand" "$APP/Contents/MacOS/"
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.freehand.app</string>
<key>CFBundleName</key><string>Freehand</string>
<key>CFBundleExecutable</key><string>Freehand</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Freehand listens from when you start a conversation until you end it. Audio is transcribed on this Mac.</string>
<key>NSAppleEventsUsageDescription</key><string>Freehand can run AppleScripts you approve.</string>
</dict></plist>
PLIST
# No developer certificate here, so sign ad hoc. The fixed requirement keeps macOS permissions valid across rebuilds.
codesign --force --sign - --identifier local.freehand.app -r='designated => identifier "local.freehand.app"' "$APP"
codesign --verify --strict "$APP" && echo "Built $PWD/$APP"
