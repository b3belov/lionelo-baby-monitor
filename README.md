<p align="center">
  <img src="assets/BabylineMonitor.png" alt="" width="112">
</p>

<h1 align="center">Babyline Monitor</h1>

<p align="center">
  Stream your Lionelo Babyline 8.4 baby monitor natively on macOS.
</p>

<p align="center">
  <a href="https://github.com/b3belov/lionelo-baby-monitor/releases/latest">Download for Apple silicon</a>
  ·
  <a href="https://github.com/b3belov/lionelo-baby-monitor/actions/workflows/release.yml">Builds</a>
</p>

Babyline Monitor is a standalone macOS app for viewing a Lionelo Babyline 8.4 (and compatible Tuya Wi-Fi cameras) in a native AppKit window and menu bar item. Starting with 1.1.0, it runs without Node.js or a separate web server.

| Mode | Window | Audio & alerts | Where to find it |
| --- | --- | --- | --- |
| Normal | Unified toolbar + bottom controls (`680 × 420` min) | Live + Sound & Movement Alerts | Dock & Menu Bar |
| Mini (`⌘⇧M`) | Borderless `16:9` corner overlay (`320 × 180`, floats on top) | Live + hover Mute / Expand | All Spaces & fullscreen apps |
| Menu Bar (`⌘W` / `×`) | Closed to taskbar (Dock icon hidden) | Native Swift audio + hardware motion alerts & macOS notifications | Menu Bar camera icon |

Your dedicated 5" handheld parent monitor remains independent over its 2.4 GHz link while Babyline Monitor streams over Wi-Fi.

## Camera setup

`go2rtc` connects through Tuya's standard WebRTC API, which requires pairing the camera in the official **Tuya Smart** app rather than *Lionelo Smart* or *Smart Life*.

1. Install **Tuya Smart** on your phone and create an account with **email and password** (avoid Apple or Google SSO).
2. In **Lionelo Smart**, open the camera → settings → **Remove Device**.
3. Hold the camera's **Reset** button for about 5 seconds until it beeps or flashes.
4. In **Tuya Smart**, tap **`+`** → **Add Device** → **Camera & Lock** → **Smart Camera (Wi-Fi)** and pair on a 2.4 GHz Wi-Fi network.

## Install

Babyline Monitor requires an Apple silicon Mac with macOS 13 or later.

1. Download the Apple silicon DMG or ZIP from the [latest release](https://github.com/b3belov/lionelo-baby-monitor/releases/latest).
2. Open the DMG and drag **Babyline Monitor.app** to **Applications**.
3. Open **Babyline Monitor**, click **Connect Tuya Smart…**, and sign in with your Tuya Smart email and password.
4. To run at sign-in, add Babyline Monitor under **System Settings → General → Login Items & Extensions → Open at Login**.

The downloadable build is ad-hoc signed and has no Apple notarization. macOS may block its first launch. Review [Apple's guidance on opening downloaded apps](https://support.apple.com/en-us/102445) or build from source below.

To verify a download, place `SHA256SUMS.txt` beside the DMG or ZIP and run `shasum -a 256 -c SHA256SUMS.txt` in that directory.

### Shortcuts

| Shortcut | Action |
| --- | --- |
| `↑` `↓` `←` `→` | Pan and tilt camera locally over Wi-Fi (hold to move, release to stop) |
| `⌘T` | Float on Top across all Spaces |
| `⌘⇧M` | Toggle `16:9` Mini Mode |
| `⌘⇧A` | Mute or unmute audio |
| `⌘R` | Reconnect stream |
| `⌘,` | Open Tuya Account sheet |
| `⌘W` / `⌘Q` | Close window into Menu Bar-only mode (keeps audio and Sound/Movement notifications active) |
| `⌥⌘Q` | Quit app completely and stop bundled `go2rtc` (also available in Menu Bar → **Quit Babyline Monitor**) |

## How it works

- The app bundles [`go2rtc`](https://github.com/AlexxIT/go2rtc) (`127.0.0.1:1984`) and starts it directly from Swift. Video and audio stream over dedicated local WebRTC (`H.264` + `PCMU/8000` over loopback `127.0.0.1:8555`), with an automatic AAC MSE fallback if WebRTC times out.
- Credentials and stream URLs are saved locally only in `~/Library/Application Support/BabylineMonitor/go2rtc.yaml` (`chmod 600`). Region selection auto-detects across Tuya data centers, and passive UDP `6667` LAN discovery identifies the local camera if Tuya's category list omits it.
- Live audio levels (from WebRTC `inbound-rtp` stats and Web Audio) and lightweight local `64 × 36` grayscale frame-difference motion detection run directly on your Mac — working in both daylight and infrared night vision while ignoring sudden full-frame exposure/IR-cut flashes.
- Click **Move** in the bottom bar (or hold the Arrow keys while the window is focused) to pan and tilt the camera directly over local Wi-Fi (Tuya v3.4 TCP `6668`, using the `localKey` from your Tuya Smart sign-in). Movement alerts pause automatically while panning, and an **Invert Controls** switch flips directions for inverted mounts.
- Closing the main window (`×` or `⌘W`) switches Babyline Monitor to **Menu Bar-only mode** (Dock icon hidden) and hands the local stream off to a native Swift RTSP monitor (`127.0.0.1:8554`) with G.711 audio metering, Apple Silicon `VideoToolbox` hardware motion detection, and optional background speaker playback — preventing macOS App Nap or hidden-WebView throttling from pausing notifications. Enable **Start in Menu Bar Only** from the Menu Bar menu to boot straight into background monitoring without opening a window; clicking any alert notification reopens the live view.
- Click **Alerts** in the bottom bar (or toggle directly in the Menu Bar) to configure **Sound Alert**, **Movement Alert**, sensitivity thresholds with live meters, and optional **Alert Chime**. Triggered alerts highlight the window, play a chime, bounce the Dock icon (when visible), and post a native macOS notification.
- Local RTSP streams (`rtsp://127.0.0.1:8554/<camera>_hd` and `_sd`) are exposed on loopback for one-click copying into VLC, IINA, or OBS.

## Build from source

Install the Xcode Command Line Tools on macOS (and Node.js once if `bin/go2rtc` has not been downloaded yet). From the repository root, run

```sh
npm run build:mac
```

The build writes the locally signed app to `dist/Babyline Monitor.app`. Run `npm run package:mac` to produce a DMG, ZIP, and `SHA256SUMS.txt` in `dist/release/`.

A zero-dependency Node.js browser viewer (`http://127.0.0.1:3840`) is also included for Windows (`start.bat`) or browser use (`start.command` / `npm start`).

## Releases

GitHub Actions builds and publishes the macOS app on `v*` tags and manual workflow runs via [Release macOS App](https://github.com/b3belov/lionelo-baby-monitor/actions/workflows/release.yml). To publish a release, commit your changes and push a version tag such as `v1.4.1`:

```sh
git tag v1.4.1 && git push origin v1.4.1
```

If a release already exists for that tag, re-running **Release macOS App** manually with the tag name rebuilds from source and replaces the attached DMG, ZIP, and `SHA256SUMS.txt`.
