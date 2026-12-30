#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Babyline Monitor"
VERSION="${1:-${APP_VERSION:-1.3.0}}"
VERSION="${VERSION#v}"
ARCH="$(uname -m)"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
RELEASE_DIR="$ROOT_DIR/dist/release"
STAGE_DIR="$ROOT_DIR/macos/build/dmg-stage"

if [[ ! -d "$APP_BUNDLE" ]]; then
  APP_VERSION="$VERSION" zsh "$ROOT_DIR/macos/build-app.sh"
fi

rm -rf "$RELEASE_DIR" "$STAGE_DIR"
mkdir -p "$RELEASE_DIR" "$STAGE_DIR"

ZIP_NAME="Babyline-Monitor-v${VERSION}-macos-${ARCH}.zip"
DMG_NAME="Babyline-Monitor-v${VERSION}-macos-${ARCH}.dmg"
ZIP_PATH="$RELEASE_DIR/$ZIP_NAME"
DMG_PATH="$RELEASE_DIR/$DMG_NAME"

echo "1/3 Creating ZIP archive ($ZIP_NAME)..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "2/3 Creating DMG disk image ($DMG_NAME)..."
cp -R "$APP_BUNDLE" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null
rm -rf "$STAGE_DIR"

echo "3/3 Generating SHA256SUMS.txt..."
(
  cd "$RELEASE_DIR"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

ls -lh "$RELEASE_DIR"
