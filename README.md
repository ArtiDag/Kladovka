# Kladovka

Kladovka turns the MacBook notch into a compact panel for media controls, calendar events, timers, and files. Hover over the notch to expand it.

[![Download for Mac · Apple Silicon](docs/images/download-macos.svg)](https://github.com/ArtiDag/Kladovka/releases/download/1.0.0/Kladovka-1.0.0.pkg)

**Version 1.0.0** · [Installation guide and release notes](https://github.com/ArtiDag/Kladovka/releases/tag/1.0.0#installation) · [All releases](https://github.com/ArtiDag/Kladovka/releases)

Requires an **Apple Silicon Mac** and **macOS 13 or later**. This preview installer is unsigned and has not been notarized by Apple. macOS Gatekeeper may block installation.

## Features

- Control music playback and see the weather, calendar, and upcoming meetings.
- Keep files and screenshots on the shelf for copying, sharing, or dragging into another app.
- Drag a file onto the notch for quick actions. Hold **⇧** for formats, **⇧⌥** for tools, or **⌃** for file actions.
- Trim MOV and MP4, select a frame to export as PNG, and rotate images with a preview. The original files are preserved.
- Run a focus timer, keep the display awake, or check system activity.

Kladovka includes English and Russian interfaces. Pick a language under **Settings → General**.

## Screenshots

![Music, weather, and the next meeting](docs/images/panel.png)

![Calendar](docs/images/calendar.png)

![File tools wheel](docs/images/file-tools.png)

## Build and test

Building requires the Xcode Command Line Tools.

```sh
xcode-select --install
./build.sh --pkg
bash Tests/run-app-audit.sh
```

The package is written to `dist/`. For Developer ID signing and notarization, see the options in [build.sh](build.sh).

Third-party notices and licenses are in [Resources/ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt) and [ThirdParty/QPDF](ThirdParty/QPDF).
