# Kladovka for macOS

**Control music, check your next meeting, and work with files from the MacBook notch.** Hover over the notch to open the panel. Timers and downloads stay visible in small indicators while you work.

[![Download for Mac · Apple Silicon](docs/images/download-macos.svg)](https://github.com/ArtiDag/Kladovka/releases/download/1.0.0/Kladovka-1.0.0.pkg)

**Version 1.0.0 · Apple Silicon · macOS 13 or later**  
[Installation and release notes](https://github.com/ArtiDag/Kladovka/releases/tag/1.0.0#installation) · [SHA-256 checksum](https://github.com/ArtiDag/Kladovka/releases/download/1.0.0/Kladovka-1.0.0.pkg.sha256)

> **Preview build.** This installer is unsigned and has not been notarized by Apple. Gatekeeper may block installation.

## See it in action

![The Kladovka panel opens when the cursor hovers over the MacBook notch](docs/images/notch-opening.gif)

[Design case study on Dprofile](https://dprofile.ru/case/199170/kladovka-dynamic-island)

## What you can do

| Use Kladovka to | How it works |
| --- | --- |
| **See what's next** | Check the weather and calendar, join your next meeting, or start a focus timer. |
| **Control playback** | Play, pause, skip, or seek from the notch. Get a quick battery readout when AirPods connect. |
| **Keep files close** | Drop files onto the shelf to use them in another app. Saved screenshots can appear there automatically. |
| **Convert and edit files** | Drag a file onto the notch for quick actions. Trim video, export a frame as PNG, or rotate an image with a preview. Processing runs locally and preserves the original file. |

## Drag and drop

Drop a file onto the notch to see actions for its type. While dragging anywhere on screen, hold **⇧** for formats, **⇧⌥** for tools, or **⌃** for file actions.

![Quick file actions opening under the notch while files are dragged, from the design portfolio](docs/images/portfolio-file-drop.jpg)

Kladovka is built with SwiftUI and AppKit. English and Russian are available under **Settings → General**.

<details>
<summary>Build and test</summary>

Build with the Xcode Command Line Tools.

```sh
xcode-select --install
./build.sh --pkg
bash Tests/run-app-audit.sh
```

The installer is written to `dist/`. See [build.sh](build.sh) for Developer ID signing and notarization.

Third-party notices and licenses are in [Resources/ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt) and [ThirdParty/QPDF](ThirdParty/QPDF).

</details>
