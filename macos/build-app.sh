#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Babyline Monitor"
APP_VERSION="${APP_VERSION:-1.4.2}"
APP_VERSION="${APP_VERSION#v}"
BUNDLE_ID="com.lionelo.babyline-monitor"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/macos/build"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
PLAYER_RES_DIR="$RES_DIR/player"
BIN_RES_DIR="$RES_DIR/bin"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"

if [[ ! -x "$ROOT_DIR/bin/go2rtc" ]]; then
  echo "Installing go2rtc binary first..."
  node "$ROOT_DIR/scripts/install-go2rtc.mjs"
fi

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$PLAYER_RES_DIR" "$BIN_RES_DIR"

echo "1/4 Generating macOS AppIcon.icns..."
swift "$ROOT_DIR/macos/generate-icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"

echo "2/4 Compiling native Swift binary (no Node.js runtime required)..."
swiftc \
  -O \
  -parse-as-library \
  -framework AppKit \
  -framework WebKit \
  -framework UserNotifications \
  -framework CryptoKit \
  -framework Security \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework VideoToolbox \
  "$ROOT_DIR/macos/TuyaService.swift" \
  "$ROOT_DIR/macos/TuyaPTZController.swift" \
  "$ROOT_DIR/macos/BackgroundMonitor.swift" \
  "$ROOT_DIR/macos/ConnectSheetController.swift" \
  "$ROOT_DIR/macos/BabylineMonitor.swift" \
  -o "$MACOS_DIR/BabylineMonitor"

echo "3/4 Bundling minimal video canvas and go2rtc..."
cp "$ROOT_DIR/macos/player/player.html" "$PLAYER_RES_DIR/"
cp "$ROOT_DIR/macos/player/video-rtc.js" "$PLAYER_RES_DIR/"
cp "$ROOT_DIR/bin/go2rtc" "$BIN_RES_DIR/go2rtc"
chmod +x "$BIN_RES_DIR/go2rtc" "$MACOS_DIR/BabylineMonitor"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>BabylineMonitor</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$APP_VERSION</string>
  <key>CFBundleVersion</key>
  <string>8</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
EOF

echo "4/4 Ad-hoc signing bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built: $APP_BUNDLE"
