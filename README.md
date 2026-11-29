# Shooot

A native macOS screenshot tool. Capture, annotate, redact and share without leaving the keyboard.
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

Shooot lives in the menu bar. macOS asks for **Screen Recording** permission the first time you capture:
it is needed to read pixels on screen. Shooot never records video.

| Shortcut | Action |
| --- | --- |
| ⇧⌘2 | Capture an area |
| ⌃⇧⌘2 | All-in-one (area, window, screen, scrolling, text) |
| ⇧⌘6 | Capture a window |
| ⇧⌘1 | Capture the full screen |
| ⇧⌘7 | Scrolling capture |
| ⇧⌘8 | Capture text (OCR) |
| ⇧⌘0 | History |

All shortcuts can be changed in Settings.

## What it does

- Area, window, full screen, scrolling and self-timer captures, with a pixel loupe.
- Editor with arrows, shapes, text, highlighter, counters, redaction, spotlight, crop, rotate and backgrounds.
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

Run the tests with `xcodebuild -scheme Shooot test`.

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/yoanbernabeu/Shooot/issues).
Pull requests are reserved for maintainers. See [CONTRIBUTING.md](CONTRIBUTING.md).

Security issues: please follow [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
