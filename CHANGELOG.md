# Changelog

All notable changes to Shooot. Versions follow [Semantic Versioning](https://semver.org).

## 0.5.0 — 2026-12-03

### Added

- Area capture: with "Adjust the area before capturing" on, drag a corner or an edge of the area to resize it before you capture.

## 0.4.0 — 2026-12-01

### Changed

- Lighter GIFs: GIF recordings are often 10 to 18 times smaller and GIFs exported from the Video studio 2 to 7 times smaller, with the same or better image quality.

### Fixed

- History: the search field and the All / Edited / Recordings filters respond to clicks again on macOS 26.
- Video studio: the Undo, Redo, Copy and Export buttons at the top of the window are visible and clickable again on macOS 26.
- Dragging a capture or a recording to the Finder keeps its name (date and time, from your file-name setting) instead of "Image PNG" or "recording.gif".

## 0.3.0 — 2026-11-29

### Added

- Video studio: turn a recording into a polished demo, on your Mac. Open it with Edit on the quick-access card or from the history.
- Automatic zooms that follow your clicks and typing; move, resize or retarget any zoom on the timeline.
- A smoother, larger cursor redrawn with click rings, and subtle motion blur on zooms and fast moves.
- Frames for 16:9, 9:16, 1:1 or the original size, with backgrounds, padding, corners and shadow. Fill keeps the action in view when a landscape recording goes vertical.
- A timeline to split, trim and speed up from 1.5× to 4×, with undo for every change.
- Export to MP4 up to 4K and 60 fps, or to GIF, saved and copied like your captures.
- Camera in recordings: pick the built-in camera, your iPhone or a USB webcam in the viewfinder bar (C). A bubble shows you on screen and stays movable in the studio.
- Keystrokes: shortcuts can be shown on screen in the studio. Only shortcuts are recorded, never the text you type.
- Captions transcribed on your Mac, editable in the studio, burned into the video or saved as an .srt file.
- Recordings stay editable in the studio from the history, and recordings polished there are never removed by history clean-up.
- Settings › Recording: prepare recordings for the Video studio (on by default) and open the studio after each recording.

### Changed

- In the video viewfinder, C now turns the camera on or off.

### Fixed

- Installing or updating with Homebrew no longer shows deprecation warnings.

## 0.2.1 — 2026-11-29

### Fixed

- The 0.2.0 release could not be built for Intel Macs. 0.2.1 is the first published build with everything listed in 0.2.0.

## 0.2.0 — 2026-11-29

### Added

- Video and GIF recording of an area, a window or the full screen (⌃⇧⌘5 and ⌃⇧⌘G), from the same viewfinder as captures. Press the shortcut again or click the timer in the menu bar to stop.
- Computer audio and the microphone of your choice for videos, toggled right in the viewfinder bar.
- Show clicks: a yellow ring marks every click in the recording.
- Recordings appear in the quick-access card and the history, with their duration.
- Colour picker (⌃⇧⌘C): copy any pixel on screen as HEX, RGB or HSL, converted to sRGB. Arrow keys move one pixel at a time, Tab switches format.
- Smart eraser in the editor (E): brush over anything and it is filled with the background around it.
- Remove background in the editor (⇧E): isolates a person, a product or a logo on transparency, on your Mac.
- Auto-balance in the editor (⇧⌘B): trims empty margins and centres the capture on a background.
- The welcome window asks for Screen Recording access, with a relaunch button when macOS needs one.

### Changed

- Pressing C during a selection copies the colour in sRGB, in your default format.

## 0.1.1 — 2026-11-29

### Fixed

- Function keys (F1–F20) can be used as shortcuts on their own, without ⌘, ⌥ or ⌃. F13–F20 now show their name instead of “?”.

## 0.1.0 — 2026-11-29

First public release.

### Added

- Area, window, full screen, scrolling and self-timer captures, with a pixel loupe.
- Editor with arrows, shapes, text, highlighter, counters, redaction, spotlight, crop, rotate and backgrounds.
- Hides personal information (emails, card numbers, IBANs, phone numbers, addresses, names, tokens) in one click.
- Text recognition and QR codes, on device.
- History where every capture stays editable, searchable by the text it contains.
- English, French and Spanish.
