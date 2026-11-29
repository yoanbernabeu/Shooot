# Roadmap

What's planned for Shooot. Items leave this file as they ship and move to [CHANGELOG.md](CHANGELOG.md).
Nothing here is a promise or a date: order reflects priority.

## Next

- **macOS 27 support** — test every capture mode, the editor and the permissions flow on macOS 27, and fix what breaks.
- **Color picker** — a dedicated shortcut to pick any pixel on screen and copy its color as HEX, RGB or CSS.
- **Screen access at first launch** — ask for Screen Recording permission in the welcome window, with a line explaining why, instead of at the first capture.

## Later

- **URL scheme** — start any capture with a `shooot://` link, so it can be triggered from Raycast, Alfred or a script.
- **Share links with your own storage** — upload a capture to your own S3-compatible bucket (AWS S3, Cloudflare R2, MinIO…) and copy a public link. Off by default, no Shooot server, keys stored in the Keychain.

## Not planned

- **Shooot cloud** — there will never be a Shooot server holding your captures.
- **Video and GIF recording** — Shooot focuses on still captures.
