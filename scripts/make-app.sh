#!/bin/sh
# Builds a release binary and wraps it in build/TotalishCommander.app
set -eu
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/TotalishCommander"
APP="build/TotalishCommander.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/TotalishCommander"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" # drawn by scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>TotalishCommander</string>
    <key>CFBundleIdentifier</key><string>dev.totalish.commander</string>
    <key>CFBundleExecutable</key><string>TotalishCommander</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
. scripts/signing.env
if [ -f "$SIGNING_KEYCHAIN" ]; then
    # Stable identity: macOS privacy permissions survive rebuilds.
    security unlock-keychain -p "$SIGNING_KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
    codesign --force --sign "$SIGNING_IDENTITY" --keychain "$SIGNING_KEYCHAIN" "$APP" 2>/dev/null
    echo "Built $APP (signed as \"$SIGNING_IDENTITY\")"
else
    codesign --force --sign - "$APP" >/dev/null 2>&1 || true
    echo "Built $APP (ad-hoc signed: macOS will ask for folder access again after each rebuild;" \
         "run scripts/create-signing-identity.sh once to fix that)"
fi
