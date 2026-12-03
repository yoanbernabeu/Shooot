# Shooot

A native macOS screenshot and screen recording tool. Capture, record, annotate, redact and share without leaving the keyboard.
Free and open source. No account, no cloud, no telemetry: everything stays on your Mac.

## Install

**One-liner**

```sh
curl -fsSL https://raw.githubusercontent.com/yoanbernabeu/Shooot/main/scripts/install.sh | bash
```

**Homebrew**

```sh
brew install yoanbernabeu/tap/shooot
```

Requires macOS 26 (Tahoe) or later, on Apple silicon or Intel.

Shooot is not notarized by Apple. Both methods remove the quarantine flag so macOS lets the app open.
If you download the zip from [Releases](https://github.com/yoanbernabeu/Shooot/releases) yourself, run:

```sh
xattr -dr com.apple.quarantine /Applications/Shooot.app
```

## First launch

Shooot lives in the menu bar. The welcome window asks for **Screen Recording** permission:
macOS requires it for any app that reads pixels on screen. Shooot only looks at your screen
when you capture or record, and never sends anything anywhere.

| Shortcut | Action |
| --- | --- |
| ⇧⌘2 | Capture an area |
| ⌃⇧⌘2 | All-in-one (area, window, screen, scrolling, text) |
| ⇧⌘6 | Capture a window |
| ⇧⌘1 | Capture the full screen |
| ⇧⌘7 | Scrolling capture |
| ⇧⌘8 | Capture text (OCR) |
| ⌃⇧⌘5 | Record a video |
| ⌃⇧⌘G | Record a GIF |
| ⌃⇧⌘C | Pick a colour on screen |
| ⇧⌘0 | History |

All shortcuts can be changed in Settings.

Other permissions are only asked when you turn on the feature that needs them: **Microphone** and **Camera**
for recordings, **Input Monitoring** to show keystrokes in the Video studio (only shortcuts are recorded,
never the text you type), and **Speech Recognition** to transcribe captions on your Mac.

## What it does

- Area, window, full screen, scrolling and self-timer captures, with a pixel loupe and an optional step to resize the area before capturing.
- Video and GIF recording of an area, a window or the full screen, with system audio, microphone and camera.
- Video studio: automatic zooms that follow your clicks and typing, a smoothed and enlarged cursor, motion blur,
  backgrounds, a movable camera bubble, keystrokes and captions transcribed on device. Cut, trim and speed up
  on a timeline, then export to 16:9, 9:16 or 1:1 as MP4 or GIF. Every recording stays editable in the history.
- Colour picker: copy any pixel on screen as HEX, RGB or HSL.
- Editor with arrows, shapes, text, highlighter, counters, redaction, spotlight, crop, rotate and backgrounds.
- Smart eraser, one-click background removal and auto-balance, on device.
- Hides personal information (emails, card numbers, IBANs, phone numbers, addresses, names, tokens) in one click.
- Text recognition and QR codes, on device.
- History where every capture stays editable, searchable by the text it contains.
- English, French and Spanish.

## Build from source

Requires Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Shooot.xcodeproj
```

The project signs with a local certificate named "Shooot Dev". Create a self-signed code signing
certificate with that name in Keychain Access, or change `CODE_SIGN_IDENTITY` in `project.yml`.

Debug builds are named "Shooot Dev" (`app.shooot.Shooot.dev`) with their own library, so they can run
next to an installed release without sharing its Screen Recording permission or history.

Run the tests with `xcodebuild -scheme Shooot test`.

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/yoanbernabeu/Shooot/issues).
Pull requests are reserved for maintainers. See [CONTRIBUTING.md](CONTRIBUTING.md).

Security issues: please follow [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
