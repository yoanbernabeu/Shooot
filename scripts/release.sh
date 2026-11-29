#!/bin/bash
# Builds a universal Release of Shooot, zips it into dist/ and updates the Homebrew cask.
#
# Usage: scripts/release.sh [version] [build-number]
#   Without arguments, the version comes from MARKETING_VERSION in project.yml.
#   CI (.github/workflows/release.yml) passes the release tag and the run number.
#
# Signing identity: SIGN_IDENTITY (CI sets "Shooot Release"), else "Shooot Dev" from project.yml.
# Releases must always be signed with the same certificate, otherwise users lose the
# Screen Recording permission on every update.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:-$(sed -n 's/.*MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)}"
BUILD="${2:-1}"
SIGNING=()
[ -n "${SIGN_IDENTITY:-}" ] && SIGNING=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY")
[ -n "$VERSION" ] || { echo "Version not found in project.yml" >&2; exit 1; }

echo "→ Shooot $VERSION ($BUILD)"
xcodegen generate >/dev/null
xcodebuild -project Shooot.xcodeproj -scheme Shooot -configuration Release \
  -derivedDataPath build/release \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" ${SIGNING[@]+"${SIGNING[@]}"} \
  clean build -quiet

APP=build/release/Build/Products/Release/Shooot.app
codesign --verify --deep --strict "$APP"
BUILT_VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
[ "$BUILT_VERSION" = "$VERSION" ] || { echo "Built version $BUILT_VERSION, expected $VERSION" >&2; exit 1; }

mkdir -p dist
ZIP="dist/Shooot-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

# Cask: version and zip checksum.
CASK=packaging/homebrew/shooot.rb
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"

echo "✓ $ZIP"
echo "  sha256 $SHA"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  { echo "zip=$ZIP"; echo "sha256=$SHA"; } >> "$GITHUB_OUTPUT"
fi
