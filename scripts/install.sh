#!/bin/bash
# Installs (or updates) Shooot from the latest GitHub release.
#   curl -fsSL https://raw.githubusercontent.com/yoanbernabeu/Shooot/main/scripts/install.sh | bash
# Shooot is not notarized by Apple: this script removes the quarantine attribute
# so macOS agrees to open it.
set -euo pipefail

REPO="${SHOOOT_REPO:-yoanbernabeu/Shooot}"
APP_NAME="Shooot.app"

if [ "$(uname)" != "Darwin" ]; then echo "Shooot only runs on macOS." >&2; exit 1; fi
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
if [ "$MAJOR" -lt 26 ]; then echo "Shooot requires macOS 26 or later." >&2; exit 1; fi

# Target folder: /Applications if possible, otherwise ~/Applications (no sudo).
DEST="/Applications"
if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi

echo "→ Looking for the latest version…"
URL=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
  | grep -o '"browser_download_url": *"[^"]*Shooot-[^"]*\.zip"' | head -1 | sed 's/.*"\(https[^"]*\)"/\1/')
[ -n "$URL" ] || { echo "No release found on github.com/$REPO." >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
echo "→ Downloading $(basename "$URL")…"
curl -fsSL "$URL" -o "$TMP/Shooot.zip"
ditto -x -k "$TMP/Shooot.zip" "$TMP"
[ -d "$TMP/$APP_NAME" ] || { echo "Invalid archive." >&2; exit 1; }

# Quit the running version before replacing it.
if pgrep -xq Shooot; then
  echo "→ Quitting Shooot…"
  osascript -e 'tell application id "app.shooot.Shooot" to quit' >/dev/null 2>&1 || pkill -x Shooot || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq Shooot || break; sleep 0.5; done
fi

rm -rf "${DEST:?}/$APP_NAME"
ditto "$TMP/$APP_NAME" "$DEST/$APP_NAME"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME" 2>/dev/null || true

echo "✓ Shooot installed in $DEST"
open "$DEST/$APP_NAME"
