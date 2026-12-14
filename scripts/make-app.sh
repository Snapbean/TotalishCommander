#!/bin/sh
# Builds a release binary and wraps it in build/TotalishCommander.app
#
# Optional environment (set by .github/workflows/release.yml):
#   VERSION=1.2.3        CFBundleShortVersionString (default 0.1.0)
#   BUILD_NUMBER=42      CFBundleVersion (default 1)
#   UNIVERSAL=1          build for arm64 and x86_64
#   DEVELOPER_ID="Developer ID Application: …"
#                        sign with that identity, hardened runtime and timestamp, ready to notarize
set -eu
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
if [ "${UNIVERSAL:-}" = 1 ]; then
    set -- -c release --arch arm64 --arch x86_64
else
    set -- -c release
fi
swift build "$@"
BIN="$(swift build "$@" --show-bin-path)/TotalishCommander"
APP="build/TotalishCommander.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/TotalishCommander"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" # drawn by scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>TotalishCommander</string>
    <key>CFBundleIdentifier</key><string>dev.totalish.commander</string>
    <key>CFBundleExecutable</key><string>TotalishCommander</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
. scripts/signing.env
if [ -n "${DEVELOPER_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP"
    echo "Built $APP $VERSION (signed as \"$DEVELOPER_ID\")"
elif [ -f "$SIGNING_KEYCHAIN" ]; then
    # Stable identity: macOS privacy permissions survive rebuilds.
    security unlock-keychain -p "$SIGNING_KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
    codesign --force --sign "$SIGNING_IDENTITY" --keychain "$SIGNING_KEYCHAIN" "$APP" 2>/dev/null
    echo "Built $APP (signed as \"$SIGNING_IDENTITY\")"
else
    codesign --force --sign - "$APP" >/dev/null 2>&1 || true
    echo "Built $APP (ad-hoc signed: macOS will ask for folder access again after each rebuild;" \
         "run scripts/create-signing-identity.sh once to fix that)"
fi
