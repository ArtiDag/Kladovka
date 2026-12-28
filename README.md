# Kladovka for macOS

**Turns the MacBook notch into a panel for music, meetings, notes, files and quick tools.** Hover over the notch and it opens.

[Русская версия](README.ru.md)

### [Download for Mac](https://github.com/ArtiDag/Kladovka/releases/latest)

Version 1.2.0 · Apple Silicon · macOS 13 or later

![Home panel with weather, music and the next meeting](docs/images/en/home.png)

## Notes with reminders

Type "Send the report tomorrow at 10 am" and Kladovka sets the reminder from the text. Reminders can repeat, be snoozed, and wait next to the notch until you respond.

![Notes](docs/images/en/notes.png)

You can also choose the day, time and repeat yourself.

![Choosing the date and time of a reminder](docs/images/en/reminder.png)

## Calendar

See the day and the whole month at once. Kladovka reminds you before a meeting and opens the call with the Join button. Meetings that are over fade out.

![Calendar with today's meetings](docs/images/en/calendar.png)

## Calculator

Percentages, unit conversion, roots and functions. The answer appears as you type, and earlier calculations stay in the history.

![Calculator](docs/images/en/calculator.png)

## Translator

Translates on your Mac and detects the language of the text. It can also read text from an image. Requires macOS 15 or later; languages are downloaded once.

![Translator](docs/images/en/translator.png)

## Files

Drag a file to the notch to keep it on the shelf, compress it, convert it or remove an image background. The original file is preserved.

![File actions in the notch](docs/images/en/files.png)

While dragging anywhere on screen, hold **⇧** for formats, **⇧⌥** for editing or **⇧⌘** for actions. A wheel opens at the pointer.

![Format wheel](docs/images/en/wheel.png)

## At a glance

Reminders, timers, downloads and the Keep display awake mode appear as small circles beside the notch.

![Circles beside the notch](docs/images/en/circles.png)

In full screen the notch stays closed and does not get in the way. Reminders, meetings and the timer still appear.

## Mail

New emails appear next to the notch. Need some quiet? Pause them for an hour or until tomorrow, and get one summary afterwards.

![New email with a pause button](docs/images/en/mail.png)

## System monitor

See what uses the processor, memory and disk, and clean up the disk from the same panel.

![CPU, memory and disk usage](docs/images/en/monitor.png)

## Also included

- Player, timer and reminders on the lock screen
- AirPods battery level when they connect
- Speech to text for audio and video files (macOS 26 or later)
- English and Russian interface

## Installation

1. Download the installer from the [latest release](https://github.com/ArtiDag/Kladovka/releases/latest) and open it.
2. The installer is not signed with an Apple Developer ID or notarized, so macOS may block it. If it does, open **System Settings → Privacy & Security** and choose **Open Anyway**.

On first launch a short welcome shows where the panel is, what it can display and how to work with files. You can open it again in **Settings → General**.

## Keyboard shortcuts

| Keys | Opens |
| --- | --- |
| ⌃⇧K | Panel |
| ⌃⇧N | Notes |
| ⌃⇧C | Calculator and translator |

You can change them in Settings. Updating from version 1.1.0 keeps the previous ones.

## Permissions

Music, timer, notes, calculator, translator and the shelf need no permissions. Everything else stays off until you turn it on, and macOS asks for access only to what you choose.

| Feature | macOS permission | Why |
| --- | --- | --- |
| Calendar | Calendars | Show meetings, remind you about them and add new ones |
| Apple Reminders | Reminders | Show a card when one is due and mark it completed |
| New emails | Automation: Mail | Read the sender and subject in the Mail app |
| Emails without delay | Full Disk Access | Read Mail notifications in the system database |
| Downloads | Downloads folder | Show the progress |
| Screenshots | The folder where macOS saves them | Put a new screenshot on the shelf and the clipboard |
| Voice input | Microphone | Turn speech into text, recognized on this Mac |
| Screen recording with ⌘⇧5 | Accessibility | Notice a recording and stop it with a button beside the notch |
| Yandex Music controls | Accessibility | Press Play or Next in its window |

## Privacy

Notes, history and settings stay on this Mac.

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
