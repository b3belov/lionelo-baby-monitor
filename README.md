# Babyline Monitor

Native macOS app (plus cross-platform Windows/browser viewer) for streaming a **Lionelo Babyline 8.4** (and compatible Tuya Wi-Fi cameras) directly to your desktop over low-latency WebRTC, powered by [`go2rtc`](https://github.com/AlexxIT/go2rtc).

## Features

- **Native macOS App (Swift / AppKit):** Unified macOS toolbar, native controls (`NSButton`, `NSSegmentedControl`, `NSSlider`, `NSLevelIndicator`, `NSSwitch`), native sign-in sheet, and zero Node.js runtime dependency.
- **Menu Bar + Background Audio:** Closing the window (`×` or `⌘W`) tucks the app into the macOS Menu Bar while keeping nursery audio and sound alerts active.
- **Float on Top & 16:9 Mini Mode:** Pin above all apps/fullscreen Spaces (`⌘T`) or collapse to a compact `320 × 180` floating corner viewer (`⌘⇧M`, resizable down to `240 × 135`) with a hover Mute/Expand HUD.
- **Nursery Sound Meter & Alerts:** Live audio level indicator with configurable threshold and native macOS sound notifications (plus an orange Menu Bar bell indicator).
- **Stream Controls:** Instant **HD / SD** switch, **Mute / Volume**, **Snapshot** (PNG saved to `~/Desktop`), native **Fullscreen**, **Reconnect**, and one-click local **RTSP URL** copy for VLC, IINA, or OBS.

## Camera Prerequisite (One-Time Setup)

The Lionelo Babyline 8.4 runs on the Tuya platform, but `go2rtc`'s direct WebRTC integration requires pairing the camera in the official **Tuya Smart** app (not *Lionelo Smart* or *Smart Life*). Your 5" handheld parent monitor continues working independently over its 2.4 GHz link.

1. Install **Tuya Smart** (iOS / Android) and register with **email + password** (avoid Apple/Google SSO).
2. In **Lionelo Smart**, open the camera → settings → **Remove Device**.
3. Hold the camera's **Reset** button for ~5 seconds until it beeps/flashes.
4. In **Tuya Smart**, tap **`+`** → **Add Device** → **Camera & Lock** → **Smart Camera (Wi-Fi)** and pair on 2.4 GHz Wi-Fi.

## Install on macOS (Apple Silicon)

1. Download the latest `.dmg` (or `.zip`) from [GitHub Releases](https://github.com/b3belov/lionelo-baby-monitor/releases).
2. Open the `.dmg` and drag **Babyline Monitor.app** into **Applications**.
3. Launch **Babyline Monitor**. *(Because releases are ad-hoc signed, right-click → **Open** on first launch, or allow it in **System Settings → Privacy & Security**.)*
4. Click **Connect Tuya Smart…** and sign in with your Tuya Smart email and password (region is auto-detected; local Wi-Fi camera ID is discovered automatically as a fallback).

### Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘T` | Toggle Float on Top |
| `⌘⇧M` | Toggle 16:9 Mini Mode |
| `⌘⇧A` | Mute / Unmute audio |
| `⌘R` | Reconnect stream |
| `⌘,` | Open Tuya Account sheet |
| `⌘W` | Hide window to Menu Bar (keeps audio & alerts running) |
| `⌘Q` | Quit app and stop bundled `go2rtc` |

## Build & Release from Source (macOS)

Requires Xcode Command Line Tools (`swiftc`, `iconutil`) and Node.js (only needed on first build to fetch `go2rtc` if `bin/go2rtc` is not present):

```sh
# Build dist/Babyline Monitor.app
npm run build:mac

# Package dist/release/*.dmg, *.zip, and SHA256SUMS.txt
npm run package:mac
```

Pushing any `v*` tag (e.g. `git tag v1.2.0 && git push origin v1.2.0`) or manually triggering the **Release macOS App** workflow in GitHub Actions builds and publishes macOS release artifacts automatically.

## Windows / Browser Mode

A zero-dependency Node.js local viewer (`http://127.0.0.1:3840`) is included for Windows or browser use (requires Node.js 18+):

- **Windows:** double-click `start.bat` or run `npm start` (auto-downloads `go2rtc.exe` on first run).
- **macOS browser mode:** double-click `start.command` or run `npm start`.

## Privacy & Local Data

- All signaling and video streaming stay between your machine, your camera, and Tuya's servers via bundled `go2rtc` bound to `127.0.0.1`.
- **macOS app config:** `~/Library/Application Support/BabylineMonitor/go2rtc.yaml` (`chmod 600`) and `.local-cameras.json`.
- **Browser/Windows mode config:** git-ignored `go2rtc.yaml` (`chmod 600`) and `.local-cameras.json` in the repo root.

## Project Layout

```text
macos/
  BabylineMonitor.swift        # Native AppKit window, toolbar, Menu Bar, Mini Mode, notifications
  TuyaService.swift            # Bundled go2rtc lifecycle, config writer, Tuya discovery, UDP 6667 LAN scan
  ConnectSheetController.swift # Native macOS Tuya sign-in modal sheet
  generate-icon.swift          # Generates macOS Retina .iconset from vector CoreGraphics
  build-app.sh                 # Builds and ad-hoc signs dist/Babyline Monitor.app
  package-release.sh           # Packages .dmg, .zip, and SHA256SUMS.txt
  player/                      # Minimal chrome-free WebRTC video canvas served by go2rtc
server.mjs, public/, lib/      # Optional cross-platform Node.js browser viewer (Windows/macOS)
scripts/install-go2rtc.mjs     # Cross-platform go2rtc binary downloader
.github/workflows/release.yml  # Automated macOS GitHub Release workflow on v* tags
```
