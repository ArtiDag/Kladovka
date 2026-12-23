# Kladovka for macOS

**Turns the MacBook notch into a panel for music, meetings, notes, files and quick tools.** Hover over the notch and it opens.

[Русская версия](README.ru.md)

### [Download for Mac](https://github.com/ArtiDag/Kladovka/releases/latest)

Version 1.1.0 · Apple Silicon · macOS 13 or later

![Home panel with weather, music and the next meeting](docs/images/en/home.png)

## Notes with reminders

Type "Send the report tomorrow at 10 am" and Kladovka sets the reminder from the text. Reminders can repeat, be snoozed, and wait next to the notch until you respond.

![Notes](docs/images/en/notes.png)

You can also choose the day, time and repeat yourself.

![Choosing the date and time of a reminder](docs/images/en/reminder.png)

## Calculator

Percentages, unit conversion, roots and functions. The answer appears as you type, and earlier calculations stay in the history.

![Calculator](docs/images/en/calculator.png)

## Translator

Translates on your Mac and detects the language of the text. It can also read text from an image. Requires macOS 15 or later; languages are downloaded once.

![Translator](docs/images/en/translator.png)

## Files

Drag a file to the notch to keep it on the shelf, compress it, convert it or remove an image background. The original file is preserved.

![File actions in the notch](docs/images/en/files.png)

While dragging anywhere on screen, hold **⇧** for formats, **⇧⌥** for tools or **⇧⌘** for actions. A wheel opens at the pointer.

![Format wheel](docs/images/en/wheel.png)

## At a glance

Reminders, timers, downloads and the Stay awake mode appear as small circles beside the notch.

![Circles beside the notch](docs/images/en/circles.png)

## Also included

- Calendar with upcoming meetings and a Join button
- New mail notifications
- Player, timer and reminders on the lock screen
- CPU, memory and disk usage
- AirPods battery level when they connect
- Speech to text for audio and video files (macOS 26 or later)
- English and Russian interface

## Installation

1. Download the installer from the [latest release](https://github.com/ArtiDag/Kladovka/releases/latest) and open it.
2. The installer is not signed with an Apple Developer ID or notarized, so macOS may block it. If it does, open **System Settings → Privacy & Security** and choose **Open Anyway**.

## Privacy

Kladovka has no account or server of its own. It goes online for the weather (Open-Meteo), for mail accounts you add, and once a day to ask GitHub for the latest version number. The version check can be turned off in **Settings → General**.

## Build from source

Requires the Xcode Command Line Tools.

```sh
xcode-select --install
./build.sh --pkg
```

The installer is written to `dist/`.

## License

[MIT](LICENSE). Bundled third-party components keep their own licenses: see [ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt) and [ThirdParty/QPDF](ThirdParty/QPDF).

[Design case study on Dprofile](https://dprofile.ru/case/199170/kladovka-dynamic-island)
