# Kladovka

Kladovka turns the MacBook notch into a compact panel for media controls, calendar events, timers, and files. Hover over the notch to expand it.

## Download

Download [Kladovka 1.0.0](https://github.com/ArtiDag/Kladovka/releases/tag/v1.0.0) for **Apple Silicon** and **macOS 13 or later**. The PKG installs Kladovka in Applications.

This first package is a preview build without Apple Developer ID signing or notarization. macOS Gatekeeper may block installation. The release includes a SHA-256 checksum alongside the package.

## Features

- Control music playback and see the weather, calendar, and upcoming meetings.
- Keep files and screenshots on the shelf for copying, sharing, or dragging into another app.
- Drag a file onto the notch for quick actions. Hold **⇧** for formats, **⇧⌥** for tools, or **⌃** for file actions.
- Trim MOV and MP4, select a frame to export as PNG, and rotate images with a preview. The original files are preserved.
- Run a focus timer, keep the display awake, or check system activity.

Kladovka includes English and Russian interfaces. Pick a language under **Settings → General**.

## Screenshots

![Music, weather, and the next meeting](https://github.com/ArtiDag/Kladovka/releases/download/v1.0.0/01-panel.png)

![Calendar](https://github.com/ArtiDag/Kladovka/releases/download/v1.0.0/02-calendar.png)

![File tools wheel](https://github.com/ArtiDag/Kladovka/releases/download/v1.0.0/03-wheel.png)

## Build and test

Building requires the Xcode Command Line Tools.

```sh
xcode-select --install
./build.sh --pkg
bash Tests/run-app-audit.sh
```

The package is written to `dist/`. For Developer ID signing and notarization, see the options in [build.sh](build.sh).

Third-party notices and licenses are in [Resources/ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt) and [ThirdParty/QPDF](ThirdParty/QPDF).
