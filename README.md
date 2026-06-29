# ScreenMaster

A tiny macOS menu-bar app for area screenshots — like ShareX on Windows.

> I came from Windows, where dragging out a region and pasting a screenshot
> anywhere just works. macOS had no nice way to do that — so I built one
> because I could.
>
> — Made by **Sakranolog**

- Press a **global hotkey** (default `⌘⇧7`) anywhere
- Drag to select an area (native macOS crosshair selection)
- The PNG is **saved to a folder** of your choice (default `~/Pictures/ScreenMaster`)
- ...and **copied to the clipboard**, ready to paste

## Build

```bash
./build.sh
open ScreenMaster.app
```

Requires the Swift toolchain (Xcode or Command Line Tools). No external dependencies.

## First run — grant Screen Recording

The first time you trigger a capture, macOS will ask for **Screen Recording**
permission (required for any screenshot tool).

1. Trigger a capture (hotkey or the menu's *Capture Area*).
2. When prompted, open **System Settings → Privacy & Security → Screen Recording**.
3. Enable **ScreenMaster**, then quit and reopen the app.

## Usage

Click the menu-bar icon (camera viewfinder) for:

- **Capture Area** — start a selection
- **Settings…** — change the save folder and record a new hotkey
- **About ScreenMaster** — the story + tips
- **Quit**

### While selecting

Once the crosshair appears you have three options:

- **Drag** — draw a rectangle to grab any region.
- **Press `Space`** — toggles into **window-capture mode**. The cursor becomes a
  camera; move it over any window (it highlights) and **click** to capture that
  whole window, including its drop shadow. Press `Space` again to go back to
  rectangle mode.
- **Press `Esc`** — cancel without capturing anything.

Either way, the result is saved to your folder and copied to the clipboard.

## Run at login (optional)

System Settings → General → Login Items → **＋** → choose `ScreenMaster.app`.
