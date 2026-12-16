# ScreenMaster — Feature Summary

A macOS menu-bar screenshot tool with ShareX-style capture and annotation.
Everything runs on your Mac; nothing is uploaded anywhere.

## Capturing

| Feature | How it works |
|---|---|
| **Global hotkey** | Default `⌘⇧7`, recordable in Settings. Works from any app. |
| **Freeze screen** | The screen holds still at the exact frame you pressed the hotkey (Settings → Capture, on by default). Turn it off to keep the screen live — video keeps playing — and the pixels are grabbed when you save. |
| **Area selection** | Drag a rectangle. A size badge shows the exact pixel dimensions. |
| **Window mode** | Press `Space`: the window under the cursor highlights, click to select its frame. `Space` again returns to area mode. |
| **Magnifier loupe** | While dragging or resizing, a zoom loupe follows the cursor for pixel-perfect edges. |
| **Multi-display** | The overlay covers every screen; select on whichever you like. |
| **Adjust before saving** | Drag the 8 white handles to resize the selection, or nudge it with `↑ ↓ ← →` (`⇧` = 10 px). |

## Recording video

| Feature | How it works |
|---|---|
| **Record hotkey** | Default `⌘⇧8`, recordable in Settings. The overlay opens in record mode (red **● REC** badge). |
| **Start instantly** | Drag an area and recording starts when you let go. `Space` + click records a window; a single click records the whole screen. |
| **From the toolbar** | Already selected an area for a screenshot? Click **●** next to ✓ (or press `⌘R`) to record that same area instead. Your annotations and privacy blurs stay on top of the video as fixed overlays. |
| **Countdown** | A 3‑2‑1 countdown gives you a moment to get ready (turn it off in Settings). |
| **Stop** | Press the record hotkey again, click **■** on the floating pill, or click the red **● 0:12** timer in the menu bar. **✕** on the pill discards the recording. |
| **Clean output** | The red dashed frame and the pill sit outside the recording and never appear in the video. |
| **Quality** | Settings → Recording: **1080p** (default) or **4K**, at **60 fps** (default) or 30 fps. The video fits inside 1920×1080 / 3840×2160 and never upscales — a small area records at its native Retina pixels. |
| **Result** | An H.264 **MP4** saved to your folder and **copied to the clipboard as a file**, so `⌘V` into Slack, Mail or Finder works. The thumbnail card shows a ▶ badge: click to play, drag out as a file. |

## Annotating

A movable floating toolbar appears once a region is selected (drag its
background or the ≡ grip to move it). Hover any button for an explanation.

| Tool | What it does |
|---|---|
| **Select** | Click an annotation to select it: drag to move, pull its endpoint/corner handles to reshape, `Delete` to remove, double-click text to rewrite it. Arrow keys nudge the selected annotation. |
| **Arrow / Line** | Drag from start to end. |
| **Rectangle / Ellipse** | Drag to outline or circle an area. Optional fill (see below). |
| **Text** | Click, type, `Return` to commit (`Esc` cancels just the text). |
| **Step numbers** | Click to stamp ① ② ③ — numbering is automatic. |
| **Blur / Pixelate** | Drag over anything that shouldn't be readable. |
| **🛡 Privacy shield** | Toggles an on-device scan of the selection (Apple Vision OCR + language tagging + pattern checks) that finds **emails, phone numbers, addresses, person names, credit cards (Luhn-checked), IBANs, SSNs, AWS/OpenAI/GitHub/Slack/Stripe keys, JWTs, bearer tokens and other high-entropy secrets**, and suggests a blur over each. Suggestions are dashed yellow boxes — click one to toggle it off/on. Nothing is ever redacted without being shown first, and it rescans when you move or resize the selection. |
| **Size** | Small / Medium / Large — affects stroke width and text size. |
| **Color** | Eight swatches. |
| **Fill** | Fill rectangles and ellipses with any swatch color — solid, 50% or 25% opacity — or no fill. Applies to the selected shape too. |
| **Memory** | Your last tool, size, color and fill are restored next capture. |

**Finishing:** `Return`, double-click inside the selection, or `✓` saves the
PNG to your folder **and** copies it to the clipboard. `⌘Z` undoes, `Esc`
cancels, `✗` cancels from the toolbar.

**Copy text (OCR):** the `⌟text⌞` button reads all text inside the selection
and puts it on the clipboard instead of an image.

**Pin to screen:** the 📌 button floats the capture as a small always-on-top
window exactly where you grabbed it — perfect for referencing while you work.
It still saves + copies. Drag to move it, hover for ✕, right-click for
Copy Image / Close All Pins.

## After the capture

- **Thumbnail card** slides into the bottom-right corner for a few seconds
  (hovering keeps it alive):
  - **Click** the thumbnail to open the file.
  - **Drag** it straight into Slack, Mail, Finder… as a real file.
  - **Open / Reveal / Undo** buttons — Undo moves the file to the Trash and
    clears the clipboard.
- Saved PNGs keep correct Retina DPI, named `Screenshot 2026-07-23 at 14.32.01.png`.

## The menu bar

- **Capture Area** — same as the hotkey.
- **Edit Last Capture** — reopens your newest screenshot in the annotator
  (crop with the handles, annotate, run the shield…). Saves as a new file.
- **Record Area** — same as the record hotkey.
- **[Recording Studio…](README.md#recording-studio)** — choose a screen or area, multiple cameras and microphones, and system playback. Saves separate files with a JSON timeline in one ZIP.
- **Recent Captures** — thumbnails of your last 6 shots and recordings (▶) with relative times:
  **click to copy to the clipboard**, hold `⌥` to reveal in Finder, plus
  Open Screenshots Folder.
- **Settings** — hotkey recorder, save folder (click the path to open it in
  Finder), freeze-screen toggle, launch at login.

## Keyboard reference

| Key | During selection | During annotation |
|---|---|---|
| `Space` | Toggle window mode | — |
| `Esc` | Cancel | Deselect → cancel (or end text editing) |
| `Return` | — | Save & copy |
| `↑ ↓ ← →` | — | Nudge selection or selected annotation (`⇧` = 10 px) |
| `⌘Z` | — | Undo last annotation |
| `Delete` | — | Remove selected annotation |
| Double-click | — | Save (inside selection) / edit text (select tool) |

## Privacy

Screenshots, OCR and the privacy shield all run entirely on-device using
Apple's built-in frameworks (ScreenCaptureKit, Vision, NaturalLanguage).
ScreenMaster makes no network connections.
