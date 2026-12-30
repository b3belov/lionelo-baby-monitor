# Lionelo Babyline 8.4 — Native macOS App (& Windows/Browser Viewer)

Local streaming viewer for the **Lionelo Babyline 8.4** paired with **Tuya Smart**, powered by [`go2rtc`](https://github.com/AlexxIT/go2rtc).

## Native macOS App (No Node.js / No `:3840` Web Server)

Download the latest `.dmg` or `.zip` from [GitHub Releases](https://github.com/b3belov/lionelo-baby-monitor/releases), drag **Babyline Monitor.app** into **Applications**, and open it *(on first launch of an ad-hoc signed build, right-click → **Open** or allow in System Settings → Privacy & Security)*.

Or build from source:

```sh
npm run build:mac
npm run package:mac
```

- Pure Swift / AppKit native UI (`NSToolbar`, `NSButton`, `NSSegmentedControl`, `NSSlider`, `NSLevelIndicator`, `NSSwitch`, native modal sheet) + bundled `go2rtc` (`127.0.0.1:1984`). Zero Node.js dependency at runtime.
- Adds both a **Menu Bar** icon (top-right) and **Dock** icon.
- Closing the window (`×` or `⌘W`) hides it to the Menu Bar while keeping nursery audio and macOS sound alerts active; quit with `⌘Q` or Menu Bar → **Quit Babyline Monitor**.
- Includes **Float on Top** (`⌘T`), **Mini Mode** (`⌘⇧M`), **Mute/Unmute** (`⌘⇧A`), **HD / SD** toggle, Desktop snapshots, and local RTSP copy.
- Credentials stay local in `~/Library/Application Support/BabylineMonitor/go2rtc.yaml` (`chmod 600`).

## Browser / Windows Mode

- **Windows:** double-click `start.bat` or run `npm start` (auto-downloads `go2rtc.exe` on first run), then open `http://127.0.0.1:3840`.
- **macOS browser mode:** double-click `start.command` or run `npm start`.
