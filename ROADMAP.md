# Roadmap

What's planned for Shooot. Items leave this file as they ship and move to [CHANGELOG.md](CHANGELOG.md).
Nothing here is a promise or a date: order reflects priority.

## Next

- **macOS 27 support** — test every capture mode, the editor and the permissions flow on macOS 27, and fix what breaks.
- **Video studio** — turn a raw recording into a polished demo, on your Mac. Automatic zoom that follows your clicks and typing, a smoothed and enlarged cursor, motion blur on fast moves. Backgrounds, padding, rounded corners and shadow, shared with the screenshot editor. Webcam bubble, keystroke overlay and captions transcribed on device. A timeline to trim, cut, speed up and adjust every zoom by hand. Export presets for social formats (16:9, 9:16, 1:1), MP4 or GIF. The project stays editable in the history, like captures.
- **Lighter GIFs** — smaller GIF files for the same quality, with a shared palette and only the pixels that change written for each frame.

## Later

- **URL scheme** — start any capture with a `shooot://` link, so it can be triggered from Raycast, Alfred or a script.
- **Magnifier annotation** — a callout that zooms into a small detail of the capture, linked to the spot it magnifies.
- **Share links with your own storage** — upload a capture to your own S3-compatible bucket (AWS S3, Cloudflare R2, MinIO…) and copy a public link. Off by default, no Shooot server, keys stored in the Keychain.

## Not planned

- **Shooot cloud** — there will never be a Shooot server holding your captures.
