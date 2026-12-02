# ScreenMaster

A tiny macOS menu-bar app for area screenshots — like ShareX on Windows.

**→ See [FEATURES.md](FEATURES.md) for the full feature tour and keyboard reference.**

> I came from Windows, where dragging out a region and pasting a screenshot
> anywhere just works. macOS had no nice way to do that — so I built one
> because I could.
>
> — Made by **Sakranolog**

- Press a **global hotkey** (default `⌘⇧7`) anywhere
- The screen **freezes** at that exact frame (optional — on by default)
- Drag to select an area, or press `Space` and click a window
- **Annotate** with a floating toolbar: arrows, lines, rectangles, ellipses,
  text, blur and pixelate
- Press `Return` (or `✓`) — the PNG is **saved to a folder** of your choice
  (default `~/Pictures/ScreenMaster`)
- ...and **copied to the clipboard**, ready to paste
- Press **`⌘⇧8`** (or ● in the toolbar) to **record the area as an MP4** instead —
  same drag, press again to stop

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

When the overlay appears the screen is frozen at that frame (turn this off in
Settings to keep it live — handy for catching the right video frame):

- **Drag** — draw a rectangle to grab any region.
- **Press `Space`** — toggles into **window-capture mode**. Move the cursor
  over any window (it highlights) and **click** to select that window's frame.
  Press `Space` again to go back to rectangle mode.
- **Press `Esc`** — cancel without capturing anything.

### Annotating

Once a region is selected, a small **movable toolbar** appears (drag its
background to move it):

- **Tools** — select/move, arrow, line, rectangle, ellipse, text, step
  numbers (①②③), blur, pixelate.
- **Adjust the region** — drag the white handles on the selection border, or
  nudge it with the arrow keys (`⇧` = 10 px). A magnifier loupe appears while
  you drag for pixel-perfect edges.
- **Edit annotations** — with the select tool, click any annotation to move
  it, drag its endpoints/corners to reshape it, double-click text to rewrite
  it, and press `Delete` to remove it.
- **🛡 Privacy shield** — toggles an on-device scan (Vision OCR, all local)
  that suggests a blur over emails, phone numbers, names, credit cards,
  API keys and tokens. Suggestions are dashed yellow boxes — click one to
  toggle it; nothing is redacted without you seeing it.
- **Size, color & fill** — S/M/L strokes, a swatch menu, and an optional
  fill for rectangles/ellipses (solid, 50% or 25%); your last tool, size,
  color and fill are remembered.
- **Copy text (OCR)** — recognizes the text in the selection and puts it on
  the clipboard instead of an image.
- **Pin** — floats the capture as a small always-on-top window right where
  you grabbed it (and still saves + copies). Hover for ✕, right-click for
  more.
- **Save** — `Return`, double-click inside the selection, or `✓`. **Undo** —
  `⌘Z`. **Cancel** — `Esc` or `✗`.

### After the capture

A thumbnail slides into the corner for a few seconds: click it to open,
**drag it straight into Slack/Mail/Finder as a file**, or use Open / Reveal /
Undo (moves the file to the Trash and clears the clipboard).

### The menu

- **Edit Last Capture** — reopens your newest screenshot in the annotator
  (saves as a new file).
- **Recent Captures** — thumbnails of your last shots: click to copy to the
  clipboard, hold `⌥` to reveal in Finder.

## Run at login (optional)

System Settings → General → Login Items → **＋** → choose `ScreenMaster.app`.
