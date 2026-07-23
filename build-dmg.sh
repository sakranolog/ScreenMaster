#!/bin/bash
set -euo pipefail

# Builds a shareable ScreenMaster.dmg (drag-to-Applications installer).
# Run ./build.sh first so ScreenMaster.app is up to date.
cd "$(dirname "$0")"

APP_NAME="ScreenMaster"
APP_DIR="$APP_NAME.app"
DMG="$APP_NAME.dmg"
VOL="$APP_NAME"

if [[ ! -d "$APP_DIR" ]]; then
    echo "✗ $APP_DIR not found. Run ./build.sh first."
    exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> Staging contents…"
cp -R "$APP_DIR" "$STAGE/$APP_DIR"
ln -s /Applications "$STAGE/Applications"

# A read-me that shows up in the mounted disk image.
cat > "$STAGE/READ ME FIRST.txt" <<'TXT'
ScreenMaster — quick install
============================

1. Drag ScreenMaster.app onto the Applications folder (shown here).

2. First launch (one time only):
   Because this app isn't from the App Store, macOS will block it the first
   time with a message like "Apple could not verify ScreenMaster…".

   • Open it once: try to launch it, then go to
       System Settings ▸ Privacy & Security
     scroll down, and click "Open Anyway" next to ScreenMaster.
     (Older macOS: right-click the app in Applications ▸ Open ▸ Open.)

   If it still won't open, paste this in Terminal (removes the download flag):
       xattr -dr com.apple.quarantine /Applications/ScreenMaster.app

3. Grant Screen Recording (required for any screenshot tool):
   The first capture will ask for it. Enable ScreenMaster under
   System Settings ▸ Privacy & Security ▸ Screen Recording,
   then quit and reopen the app once.

How to use
----------
• It lives in the menu bar (camera-viewfinder icon), not the Dock.
• Press the hotkey (default ⌘⇧7) anywhere — the screen freezes at that frame.
• Drag a region, OR press Space to grab a whole window, OR Esc to cancel.
• A floating toolbar lets you add arrows, shapes, text, step numbers and
  blur — hover any button for help. The 🛡 button auto-suggests blurring
  emails, names and keys (all on-device, nothing leaves your Mac).
• Press Return (or ✓) to finish: every shot is saved to your chosen folder
  AND copied to the clipboard. A corner thumbnail lets you drag it straight
  into Slack/Mail as a file.
• Change the hotkey / folder / freeze mode under the menu ▸ Settings.

Made by Sakranolog.
TXT

echo "==> Creating $DMG…"
rm -f "$DMG"
hdiutil create -volname "$VOL" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

SIZE="$(du -h "$DMG" | cut -f1 | tr -d ' ')"
echo "==> Done: $(pwd)/$DMG  ($SIZE)"
echo "    Share this file. Friends drag the app to Applications and follow READ ME FIRST."
