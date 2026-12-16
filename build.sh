#!/bin/bash
set -euo pipefail

# Build ScreenMaster and assemble a macOS .app bundle.
cd "$(dirname "$0")"

APP_NAME="ScreenMaster"
APP_VERSION="2.2"
BUNDLE_ID="com.screenmaster.app"
BUILD_DIR=".build/release"
APP_DIR="$APP_NAME.app"

echo "==> Compiling (release)…"
swift build -c release

echo "==> Assembling ${APP_DIR}…"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>Record the cameras you select as separate videos in an editing bundle.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Record selected microphone audio in an editing bundle.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Record system sound as a separate track in an editing bundle.</string>
    <key>NSCameraUseContinuityCameraDeviceType</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

IDENTITY="ScreenMaster Self-Signed"
SIGN_KEYCHAIN="$HOME/Library/Keychains/screenmaster-signing.keychain-db"
SIGN_PASSFILE="$HOME/Library/Keychains/.screenmaster-signing.pass"
# Make sure the dedicated signing keychain is unlocked (e.g. after a reboot).
if [[ -f "$SIGN_KEYCHAIN" && -f "$SIGN_PASSFILE" ]]; then
    security unlock-keychain -p "$(cat "$SIGN_PASSFILE")" "$SIGN_KEYCHAIN" 2>/dev/null || true
fi
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
    echo "==> Signing with stable identity \"$IDENTITY\"…"
    codesign --force --deep --sign "$IDENTITY" "$APP_DIR"
else
    echo "==> Ad-hoc signing (run ./make-signing-cert.sh once to stop repeated"
    echo "    Screen Recording prompts on every rebuild)…"
    codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true
fi

if [[ "${INSTALL_APP:-1}" == 0 ]]; then exit 0; fi

echo "==> Installing to /Applications…"
killall "$APP_NAME" 2>/dev/null || true
rm -rf "/Applications/$APP_DIR"
cp -R "$APP_DIR" "/Applications/$APP_DIR"

echo "==> Done. Installed at /Applications/$APP_DIR"
echo "    Launch with:  open \"/Applications/$APP_DIR\""
