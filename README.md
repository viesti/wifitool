# wifitool

A macOS Wi-Fi signal-strength debugging tool written in **jank (ClojureNative)** using a small Objective-C++ (`CoreWLAN` + `CoreLocation`) bridge.

<img width="817" height="258" alt="file-40d2ffcc7a7676410162a7ec6c3aff1c" src="https://github.com/user-attachments/assets/caa1b0a1-86f4-430e-b962-e2c34cf8559e" />


## Why a `.app` bundle?

Starting in macOS 14.4+, Apple treats Wi-Fi SSIDs and BSSIDs as location data. Bare CLI binaries cannot receive or persist macOS Location Services permissions cleanly, so `CoreWLAN` redacts SSIDs/BSSIDs to `nil` when run outside a signed `.app` bundle.

`build.sh` compiles the native bridge, AOT-compiles `wifitool.main` into a standalone static-runtime binary, wraps it into `build/WifiTool.app` with `resources/Info.plist`, and signs it with your local `Apple Development` identity (falling back to ad-hoc `-` if none is available).

## Build & Run

Build the signed app bundle:

```bash
./build.sh
```

Run a single scan (from inside the `.app` bundle so macOS prompts for Location Services and returns unredacted SSIDs/BSSIDs):

```bash
./build/WifiTool.app/Contents/MacOS/wifitool
```

Watch mode (refreshes every 2 seconds by default):

```bash
./build/WifiTool.app/Contents/MacOS/wifitool --watch
./build/WifiTool.app/Contents/MacOS/wifitool --watch 1 --sort ap
```

Inspect raw 802.11 Information Elements (useful for checking vendor-specific `0xdd` AP name broadcasts, e.g., UniFi's **Settings → WiFi → [SSID] → Show AP Name in Beacon**):

```bash
./build/WifiTool.app/Contents/MacOS/wifitool --dump-ies
```

Show CLI options:

```bash
./build/WifiTool.app/Contents/MacOS/wifitool --help
```

Fast JIT development loop (note: SSIDs/BSSIDs will be redacted when running outside `WifiTool.app`):

```bash
./build.sh run
./build.sh run -- --sort channel
```

## Troubleshooting Location Services

- On first launch of `./build/WifiTool.app/Contents/MacOS/wifitool`, macOS should prompt to allow Location Services for **WifiTool**.
- If SSIDs/BSSIDs still appear as `<redacted>` or `<hidden/redacted>`, open **System Settings → Privacy & Security → Location Services** and enable **WifiTool**.
- To reset the TCC prompt for `net.tiuhti.wifitool`:

```bash
tccutil reset LocationServices net.tiuhti.wifitool
```
