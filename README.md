# IQOS CLI & StickTracker

<div align="center">

**Count your IQOS ILUMA sticks automatically — straight from the device's own counter, over USB or Bluetooth — and control the device from the terminal.**
A cross-platform command-line tool, a macOS menu-bar app with a desktop widget, and a Windows tray app.

[![Rust](https://img.shields.io/badge/rust-1.92%2B-orange.svg?style=flat-square&logo=rust)](https://www.rust-lang.org/)
[![Swift](https://img.shields.io/badge/swift-5.9%2B-F05138.svg?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![License](https://img.shields.io/badge/license-GPL--3.0-blue.svg?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-lightgrey.svg?style=flat-square)](#-platform-support)
[![CI](https://github.com/yxod/iqos_cli/actions/workflows/ci.yml/badge.svg)](https://github.com/yxod/iqos_cli/actions/workflows/ci.yml)

[Features](#-features) • [Installation](#-installation) • [Quick Start](#-quick-start) • [Commands](#-commands-reference) • [macOS App](#-macos-app) • [Windows App](#-windows-tray-app) • [Contributing](#-contributing)

<img src="docs/main.png" width="300" alt="StickTracker menu-bar panel"> <img src="docs/achievements.png" width="300" alt="Achievements">

</div>

---

## Table of Contents

- [Overview](#-overview)
- [Architecture](#-architecture)
- [Features](#-features)
- [Device Compatibility](#-device-compatibility)
- [Platform Support](#-platform-support)
- [Installation](#-installation)
- [Quick Start](#-quick-start)
- [Commands Reference](#-commands-reference)
- [Examples](#-examples)
- [macOS App](#-macos-app)
- [Windows Tray App](#-windows-tray-app)
- [How Stick Counting Works](#-how-stick-counting-works)
- [Protocol Notes](#-protocol-notes)
- [Troubleshooting](#-troubleshooting)
- [Development](#-development)
- [Contributing](#-contributing)
- [Disclaimer](#-disclaimer)
- [License](#-license)

## 📖 Overview

The IQOS ILUMA holder keeps a **lifetime counter of heated sticks**. This project reads that counter, either from the
charger case over a USB cable or over Bluetooth LE. Every increase is turned into an entry in a local stick log.
From the log you get today's count against a daily limit, time since the last stick, history, spending and streaks.

> [!IMPORTANT]
> **Stick counts are exact, but the times of device-counted sticks are estimates.** The device only reports *how many*
> sticks were used since the last reading, not *when*. Each stick's time is a guess, and it can be hours off when the
> device wasn't read for a long time. Treat time-of-day statistics (last stick, intervals, hour-of-day charts) as rough
> indications. Sticks you log by hand keep their exact time. See [How Stick Counting Works](#-how-stick-counting-works).

- **`iqos_cli`** — a one-binary command-line tool for macOS, Linux and Windows. It reads the device, keeps the log
  (`sync`/`watch`), prints statistics and **controls the device — over USB or Bluetooth**: brightness, vibration,
  FlexPuff, FlexBattery, Smart Gesture, AutoStart, lock/unlock and Find My IQOS. Use `--json` for scripts and status bars.
- **StickTracker.app** — a native macOS menu-bar app. It polls the device in the background and has a desktop widget,
  notifications, a history calendar and achievements.
- **StickTracker for Windows** — a system-tray app. The icon shows today's count, colored by your limit, and the menu
  shows your stats, logs sticks, syncs the device and changes settings. It reads the case over USB every 2 minutes.

The CLI and the app use the same data file on each platform, so they always agree.

## 🏗 Architecture

```
iqos_cli + iqos_tray (Rust)              StickTracker.app (Swift, macOS)
├─ src/protocol.rs  SCP frames, CRC      ├─ StickCore   SCP, IOKit HID, CoreBluetooth
├─ src/device.rs    hidapi + btleplug    ├─ StickTracker  menu-bar UI, stats, achievements
├─ src/control.rs   device control ──┐   └─ Widget        WidgetKit extension
├─ src/store.rs     stick log, sync  └─ iqos crate (V-VX/iqos): settings commands over BLE
├─ src/main.rs      CLI commands, output
└─ tray/            Windows tray app (tray-icon + tao)
                    └──── shared data.json (macOS) ────┘
```

Everything works offline and the data stays on your computer. The project contains no PMI code, keys or cloud calls.
Stick counting and USB support come from public descriptions and black-box observation of a device we own (see
[Protocol Notes](#-protocol-notes)). Device control uses the [`iqos`](https://github.com/V-VX/iqos) crate, which also
powers [hauntedfail/iqos_cli](https://github.com/hauntedfail/iqos_cli).

## ✨ Features

**iqos_cli**
- **Device reading** — the stick counter, the holder's serial number and every telemetry counter over **USB HID** or
  **Bluetooth LE**, plus the battery level over Bluetooth
- **Automatic counting** — `sync` turns counter growth into sticks; `watch` keeps syncing on a schedule
- **Estimated timestamps** — the device doesn't record when a stick was smoked, so times are guessed. Sticks found
  after a long gap (overnight, a day without the cable) are spread over your usual hours instead of piling up at the
  reading time. These times are **approximate** and marked with `~`.
- **Statistics** — today vs. limit, time since last stick, average interval, week, month, spending, packs
- **History** — per-day bar chart, the sticks of any day, manual `add`/`undo`
- **Export** — CSV or JSON; every command supports `--json`
- **Integration with the macOS app** — while StickTracker.app runs, the CLI sends edits to it instead of touching the file
- **Device info & diagnosis** — model, serial, firmware, product numbers, battery voltage, lifetime stick count, days used
- **Settings** — LED brightness, vibration events, FlexPuff, FlexBattery (performance/eco, pause mode), Smart Gesture, AutoStart
- **Lock / unlock** and **Find My IQOS** (vibrate until you press Enter)

**StickTracker.app (macOS)**
- Today's count and time since the last stick right in the menu bar
- Auto-detects the charger case on USB, reads it every 2 minutes, and offers Bluetooth on demand
- 7/30-day and hour-of-day charts, history calendar with editing (add, move, delete, undo)
- Desktop widget (small and medium) with a **+** button
- Notifications: almost at the limit, limit reached, limit exceeded, low battery, new achievement
- 13 achievements: limit streaks, clean day, quiet nights, 4/6-hour breaks, better week, savings

## 📱 Device Compatibility

| Feature | ILUMA i PRIME | ILUMA i / ILUMA i ONE | ILUMA / ILUMA PRIME / ILUMA ONE | IQOS 3 DUO and older, lil |
|---|:---:|:---:|:---:|:---:|
| Read counters over USB | ✅ | ⚠️ | ⚠️ | ❌ |
| Read counters over Bluetooth | ✅ | ⚠️ | ⚠️ | ❌ |
| Stick counter (`C9-8E`) | ✅ | ⚠️ | ⚠️¹ | ❌ |
| Battery level (Bluetooth) | ✅ | ⚠️ | ⚠️ | ❌ |
| Separate counts per holder (serial number) | ✅ | ⚠️ | ⚠️ | ❌ |
| Info, diagnosis | ✅ USB · 🅸 | 🅸 | 🅸 | ❌ |
| Brightness, vibration, lock/unlock, Find My IQOS | ✅ USB² · 🅸 | 🅸 | 🅸 | ❌ |
| Smart Gesture | 🅸 | 🅸 | ILUMA, ILUMA PRIME 🅸 | ❌ |
| AutoStart | ✅ USB² · 🅸 | 🅸 | — | ❌ |
| FlexPuff, FlexBattery | ✅ USB² · 🅸 | ILUMA i only 🅸 | — | ❌ |

✅ verified on a real device · 🅸 provided by the [`iqos`](https://github.com/V-VX/iqos) crate, which declares support for these models ·
⚠️ same protocol family, expected to work but not yet confirmed — reports welcome · ❌ different protocol · — not available on that model

¹ If your model reports the stick counter under another tag, pick it with the `counterTag` setting (the menu-bar app has a picker).
² Reading the setting verified over USB. Writing verified for brightness; the other writes use the same path.

## 💻 Platform Support

| | macOS 13+ | Linux | Windows 10+ |
|---|:---:|:---:|:---:|
| Statistics, history, add/undo, export | ✅ | ✅ | ✅ |
| `device` / `sync` over USB | ✅ tested | ⚠️ built by CI | ⚠️ built by CI |
| `device` / `sync` over Bluetooth | ⚠️² | ⚠️ (BlueZ) | ⚠️ |
| Device control over USB | ✅ tested | ⚠️ built by CI | ⚠️ built by CI |
| Device control over Bluetooth | ⚠️² | ⚠️ (BlueZ) | ⚠️ |
| Menu-bar / tray app | ✅ | — | ⚠️ built by CI |
| Desktop widget | ✅ | — | — |

² Tested in the macOS app. The CLI asks for Bluetooth permission for your terminal app the first time.

## 📦 Installation

### One-Line Install

| What | Command |
|---|---|
| **macOS app** (menu bar) | `curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-app.sh \| sh` |
| **Windows app** (tray), PowerShell | `irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-tray.ps1 \| iex` |
| **CLI**, macOS / Linux | `curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.sh \| sh` |
| **CLI**, Windows PowerShell | `irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.ps1 \| iex` |

Every script downloads the latest release, verifies it against `SHA256SUMS.txt` and installs it. The app installers
also start the app. The macOS app installer clears the Gatekeeper quarantine flag, so the unsigned app opens without a
warning (see [Gatekeeper](#gatekeeper-the-app-cant-be-opened-macos)).

### Installer Script (macOS / Linux)

```bash
curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.sh | sh
```

The script picks the right release for your OS and CPU, checks it against `SHA256SUMS.txt` and installs `iqos_cli` to
`~/.local/bin` (or `/usr/local/bin`). Options:

```bash
curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.sh | IQOS_CLI_VERSION=v1.0.0 sh
curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.sh | IQOS_CLI_INSTALL_DIR="$HOME/bin" sh
```

### Installer Script (Windows, PowerShell)

```powershell
irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.ps1 | iex
```

Installs to `%LOCALAPPDATA%\iqos_cli` and adds it to your user `PATH`.

### Manual Download

Grab a package from [Releases](https://github.com/yxod/iqos_cli/releases):

| File | Platform |
|---|---|
| `iqos_cli-macos-universal.tar.gz` | macOS (Apple Silicon + Intel) |
| `iqos_cli-linux-x86_64.tar.gz` | Linux x86_64 |
| `iqos_cli-linux-aarch64.tar.gz` | Linux ARM64 (Raspberry Pi 4/5, etc.) |
| `iqos_cli-windows-x86_64.zip` | Windows x64 |
| `StickTracker-macos.zip` | macOS menu-bar app with widget (Apple Silicon + Intel) |
| `StickTracker-windows-x86_64.zip` | Windows tray app |

### From Source

Requires **Rust 1.92+** ([rustup.rs](https://rustup.rs/)). On Linux also install `libudev-dev libdbus-1-dev pkg-config`.

```bash
git clone https://github.com/yxod/iqos_cli.git
cd iqos_cli
cargo build --release
./target/release/iqos_cli --help
```

### Linux: USB Permissions

Allow your user to access the charger case without `sudo`:

```bash
sudo cp packaging/linux/99-iqos.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules && sudo udevadm trigger
```

## 🚀 Quick Start

1. Connect the IQOS charger case to the computer with a **data** USB cable. Put the holder in the case and wake the device.
2. Read it:
   ```bash
   iqos_cli device
   ```
3. Set your daily limit and pack price:
   ```bash
   iqos_cli config limit 15
   iqos_cli config pack-price 110
   ```
4. Start counting. The first `sync` remembers the counter, and later ones add the sticks smoked since then:
   ```bash
   iqos_cli sync            # once
   iqos_cli watch --every 2 # keep syncing while the case is plugged in
   ```
5. See your day:
   ```bash
   iqos_cli
   ```

On macOS you can skip steps 3–4 and run [StickTracker.app](#-macos-app), which counts in the background. `iqos_cli` then reads the same log.

## 📚 Commands Reference

### Statistics

| Command | Description |
|---|---|
| `iqos_cli` / `iqos_cli status` | Today vs. limit, time since last stick, average interval, week, month, spending |
| `iqos_cli today` | Sticks recorded today, with source (device/manual) and gaps |
| `iqos_cli day <YYYY-MM-DD\|yesterday>` | Sticks of a given day |
| `iqos_cli history [--days N]` | Per-day bar chart (default 14 days) |
| `iqos_cli export` | All sticks as CSV (`--json` for JSON) |

### Device

| Command | Description |
|---|---|
| `iqos_cli device` | Read the stick counter, holder ID and all counters (battery over Bluetooth) |
| `iqos_cli sync` | Read the device and record new sticks |
| `iqos_cli watch [--every MIN]` | Sync every N minutes (default: 2, over USB) |

### Device Control (USB or Bluetooth)

Control commands use the cable when the charger case is plugged in, and Bluetooth otherwise (force with `--via usb` /
`--via ble`). Over USB there's no Bluetooth pairing or scanning. The [`iqos`](https://github.com/V-VX/iqos) crate has no USB
backend, so `iqos_cli` provides one. The battery level is only available over Bluetooth.

| Command | Description | Compatibility |
|---|---|---|
| `iqos_cli info` | Model, serial, firmware, product numbers, battery level and voltage | All ILUMA |
| `iqos_cli battery` | Battery level and voltage | All ILUMA |
| `iqos_cli diagnosis` | Lifetime stick count, days used, battery voltage | All ILUMA |
| `iqos_cli brightness [high\|low]` | Show or set LED brightness | All ILUMA |
| `iqos_cli vibration [<flag> <on\|off> ...]` | Show or set vibration. Flags: `heating`, `starting`, `puffend`, `terminated`, `charge`¹ | All ILUMA |
| `iqos_cli flexpuff [on\|off\|status]` | FlexPuff | ILUMA i / i PRIME |
| `iqos_cli flexbattery [performance\|eco]` | FlexBattery mode | ILUMA i / i PRIME |
| `iqos_cli flexbattery pause <on\|off>` | FlexBattery pause mode | ILUMA i / i PRIME |
| `iqos_cli smartgesture <on\|off>` | Smart Gesture | ILUMA, ILUMA PRIME, ILUMA i series |
| `iqos_cli autostart [on\|off\|status]` | Start heating automatically | ILUMA i series |
| `iqos_cli lock` / `iqos_cli unlock` | Lock / unlock the device | All ILUMA |
| `iqos_cli findmyiqos [--seconds N]` | Vibrate until Enter is pressed (or for N seconds) | All ILUMA |

¹ `charge` is available on holder-based models (ILUMA, ILUMA PRIME, ILUMA i, ILUMA i PRIME).

### Log & Settings

| Command | Description |
|---|---|
| `iqos_cli add [--at HH:MM\|ISO8601]` | Record a stick now or at a given time |
| `iqos_cli undo` | Remove the most recent stick |
| `iqos_cli config` | Show settings and the data file path |
| `iqos_cli config <limit\|pack-price\|pack-size\|currency> <value>` | Change a setting (`limit 0` = no limit) |

### Global Options

| Option | Description |
|---|---|
| `--json` | Machine-readable output for every command |
| `--data <path>` / `IQOS_CLI_DATA` | Use another data file |
| `-v`, `--verbose` | Print raw device frames to stderr |
| `--via <auto\|usb\|ble>` | Link to the device. Default: USB when the case is plugged in, otherwise Bluetooth (`watch` defaults to USB) |
| `--model <model>` | Set the model when it can't be detected: `iluma`, `iluma-prime`, `iluma-one`, `iluma-i`, `iluma-i-prime`, `iluma-i-one` |
| `--timeout <S>` | Bluetooth scan timeout (default 20 s) |
| `-h`, `--help` / `-V`, `--version` | Help / version |

Data file location: macOS `~/Library/Application Support/StickTracker/data.json` (shared with the app),
Linux `~/.local/share/iqos_cli/data.json`, Windows `%APPDATA%\iqos_cli\data.json`.

## 💡 Examples

### Today

```console
$ iqos_cli
Today     7 / 15  █████████░░░░░░░░░░░  8 left
Last      29 min ago  at 08:32
Interval  6 min average today
Week      17
Month     17  · 94 ₴  (0.8 packs)
Per day   8.5 average over 2 d
```

### Device

```console
$ iqos_cli device
IQOS ILUMA i PRIME  via USB
Stick counter  4614  (C9-8E, lifetime sticks on this holder)
Counters       C0-14=7 C0-17=1129 C0-18=90 C0-1D=692 C0-1E=3572 C9-17=1078 C9-18=13 C9-20=3567 C9-8E=4614
```

### Sync

```console
$ iqos_cli sync
09:01 counter 4614 remembered as the starting point; new sticks will be counted from now on
$ iqos_cli sync
11:42 2 new stick(s) at ~10:05, ~11:10 (estimated) — today: 9
```

### History

```console
$ iqos_cli history --days 5
Mon 16 Nov   12  ████████████████████████░░░░░░
Tue 17 Nov   15  ██████████████████████████████
Wed 18 Nov    9  ██████████████████░░░░░░░░░░░░
Thu 19 Nov   10  ████████████████████░░░░░░░░░░
Fri 20 Nov    7  ██████████████░░░░░░░░░░░░░░░░
limit 15 per day
```

### Device Control

```bash
iqos_cli info
iqos_cli brightness low
iqos_cli vibration puffend off heating on
iqos_cli flexbattery eco
iqos_cli flexbattery pause on
iqos_cli autostart off
iqos_cli findmyiqos --seconds 10
iqos_cli --model iluma-i-prime lock   # when the model isn't detected
```

### Scripting

```bash
iqos_cli status --json | jq '.today'                # e.g. for a status bar
iqos_cli export > sticks.csv
iqos_cli add --at 07:45                             # forgot to log one
```

## 🍎 macOS App

<div align="center">
<img src="docs/history.png" width="280" alt="History"> <img src="docs/settings.png" width="280" alt="Settings"> <img src="docs/main-dark.png" width="280" alt="Dark mode">
</div>

**Install in one command** (Apple Silicon and Intel):

```bash
curl -fsSL https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-app.sh | sh
```

**Or manually:** download `StickTracker-macos.zip` from [Releases](https://github.com/yxod/iqos_cli/releases), unzip
it, move `StickTracker.app` to `/Applications` and open it. The first launch is blocked by Gatekeeper because the
release is not signed with a paid Apple certificate. See the [Gatekeeper](#gatekeeper-the-app-cant-be-opened-macos)
steps below.

> [!NOTE]
> **The desktop widget needs your own build.** macOS only shows widgets from apps signed with a real developer
> certificate. The release is signed ad-hoc, so the menu-bar app works fully but the widget won't appear. To get the
> widget, build the app yourself with a free *Apple Development* certificate (below), then add it via right-click on
> the desktop → **Edit Widgets** → *StickTracker*.

**Build from source** (macOS 13+, Swift 5.9; Xcode only needed for the widget's signing certificate):

```bash
cd macos
./install.sh      # builds, installs to /Applications, registers the widget, launches
```

Notes:
- **The widget needs a real code signature.** macOS hides ad-hoc-signed widgets, so `build_app.sh` signs with your
  *Apple Development* certificate when one exists (Xcode → Settings → Accounts → Manage Certificates). The extension is
  linked with `-e _NSExtensionMain`. Without it ExtensionFoundation crashes at launch.
- Links handled by the app: `sticktracker://add[?at=ISO8601]`, `sticktracker://undo`, `sticktracker://open`.

## 🪟 Windows Tray App

**Install in one command** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-tray.ps1 | iex
```

This installs to `%LOCALAPPDATA%\StickTracker`, adds a Start menu shortcut and starts the app.

**Or manually:** download `StickTracker-windows-x86_64.zip` from [Releases](https://github.com/yxod/iqos_cli/releases),
unzip it and run `StickTracker.exe`. SmartScreen may warn because the build is not code-signed: choose **More info →
Run anyway**. The icon appears in the notification area. Drag it out of the overflow (^) to keep it visible.

- **Icon** — today's count. Gray: none yet. Blue: under the limit. Orange: close to it. Red: over it. Hover for the time since the last stick.
- **Menu** — today/limit, last stick, week/month/spending, *Log a stick*, *Undo*, *Sync now (USB)*, *Sync via Bluetooth*,
  *Open statistics…* (30-day and hour-of-day charts in your browser).
- **Settings** — daily limit, pack price, sticks per pack, currency, limit notifications, *Start with the system*, *Open data folder*.
- **Automatic** — while the charger case is on USB, the app reads it every 2 minutes and records new sticks. You get a
  notification when you are close to, at, or over the limit.

Data: `%APPDATA%\iqos_cli\data.json`, shared with `iqos_cli`. Build from source with
`cargo build --release -p iqos_tray`. The same code also runs on macOS for development.

## 🔢 How Stick Counting Works

- The holder's telemetry counter `0x8E` (address `0xC9`) grows by exactly **1 per heated stick**. Tested on ILUMA i PRIME:
  it doesn't move when the device wakes up or the holder is taken out. Other counters (`C0-1E`, `C9-20`, `C0-17`) also
  grow on wake-ups, so they are not used.
- **Each holder is counted separately.** The counter lives in the holder, and every reading also reads the holder's
  serial number, so switching between holders (a spare, or a replacement) never creates phantom sticks. A holder
  seen for the first time is remembered as a starting point.
- The holder answers **only while it sits in the charger case**. Readings without it are skipped and nothing is lost:
  the next reading with the holder catches up.
- **Times are estimates, not measurements.** The device does not say *when* a stick was smoked, only that the counter
  went up between two readings. The time assigned to each new stick is a guess within that gap:
  - gaps up to 3 h: sticks are spread evenly across the gap;
  - longer gaps: sticks follow your hour-of-day pattern from the last 30 days. Without enough history they are placed
    at the reading time.

  The error grows with the gap. With USB polling every 2 minutes (`watch`, or the apps) times are usually within a
  couple of minutes. After a night or a day without reading they can be hours off. Counts and daily totals are not
  affected. Device-counted sticks are shown as *device* / *auto* with a `~` before the time, and you can correct them
  in the macOS app's history or log sticks by hand for exact times.
- The stick-by-stick history the official app shows is behind an authenticated PMI cloud session. This project doesn't try to
  bypass it.

## 🔬 Protocol Notes

SCP frames are identical over USB and BLE: `00 <addr> <header> …`. Addresses: `C0` is the charger case, `C9` is the holder.
The header has bits `0x80` (response), `0x20` (error) and `0x10` (extended: length in byte 3, CRC-16/OPENSAFETY-B,
poly `0x755B`, little-endian at the end). Classic frames end with CRC-8 (poly `0x07`). Both checksums start at byte 2.

| Transport | Details |
|---|---|
| USB HID | VID `0x2759`, PID `0x0003`, usage page `0xFF00`, 64-byte reports. `0x3F` carries a whole frame `[3F, len, frame w/o prefix]`; `0x40` carries segments `[40, len+1, (0x80 if first)\|parts left, data]` |
| Bluetooth LE | Service `daebb240-b041-11e4-9e45-0002a5d5c51b`; commands `e16c6e20-b041-11e4-a4c3-0002a5d5c51b` (write with response + notify; each notification starts with "parts left"); battery `f8a54120-b041-11e4-9be7-0002a5d5c51b` (level in byte 2). ILUMA i PRIME advertises without a name |

| Read command | Result |
|---|---|
| `10 02 01 01` (telemetry) | 8-byte records: value u16 LE at [4..5], tag at [7] |
| `00 04` | Device clock: `DA 07 01 01` (epoch 2010-01-01) + seconds u32 LE |
| `00 06` | List of supported classic commands |
| `01 02` | Error `03 00` — protected (stick history) |

Only read commands were used. The classic command set includes reset and lock commands, and none of them are sent.

## 🛠 Troubleshooting

### `no IQOS found on USB`
- Use a **data** cable. Many USB-C cables only charge. The case should show up as *IQOS ILUMA…* in the system's USB device list.
- Wake the device (press the button or take the holder out), then plug it in again. A sleeping case may drop off the USB bus.
- Connect directly, not through a monitor or hub.
- **Linux:** install the [udev rule](#linux-usb-permissions).

### `holder is not in the case`
The stick counter lives in the holder, which answers only while docked. Put it back in the case and run `sync` again.

### Bluetooth: device not found
Wake the device and turn off Bluetooth in the IQOS phone app, because the holder only talks to one host at a time. On
macOS, allow Bluetooth for your terminal app in *System Settings → Privacy & Security → Bluetooth*.

### `could not detect the model`
Some devices (for example ILUMA i PRIME) advertise without a name. Then the model is taken from the Device Information
service. If that fails too, pass it with `--model`, e.g. `iqos_cli --model iluma-i-prime info`.

### `StickTracker.app is running and already counts sticks`
On macOS the app owns the counting. Use `iqos_cli device` to only read, or `--data` for a separate log.

### Gatekeeper: "the app can't be opened" (macOS)

The release builds are not notarized by Apple, so macOS blocks the first launch of a downloaded copy with *"Apple could
not verify StickTracker is free of malware"*. This is expected for free open-source builds. Choose one way:

**A. Terminal (fastest):** remove the quarantine flag, then open the app normally.

```bash
xattr -dr com.apple.quarantine /Applications/StickTracker.app
open /Applications/StickTracker.app
```

For a manually downloaded CLI binary:

```bash
xattr -d com.apple.quarantine ./iqos_cli
```

**B. System Settings:**
1. Try to open the app once and click **Done** in the warning.
2. Open **System Settings → Privacy & Security** and scroll down to *Security*.
3. Next to *"StickTracker" was blocked to protect your Mac*, click **Open Anyway**. Confirm with your password or Touch ID.
4. Open the app again and click **Open Anyway**.

On macOS 15 and later, right-click → **Open** no longer skips this check, so use A or B. The one-line installers
download with `curl`, which doesn't set the quarantine flag, and also clear it, so they skip this step.

### The widget does not appear in the gallery (macOS)
Release builds are signed ad-hoc and macOS hides ad-hoc widgets. Build the app yourself with an *Apple Development*
certificate (see [macOS App](#-macos-app)). If `codesign` says `unable to build chain`,
install Apple's [WWDR G3 intermediate certificate](https://www.apple.com/certificateauthority/).

## 🧑‍💻 Development

```bash
cargo test                                   # protocol and log tests (real device frames)
cargo clippy -- -D warnings
cargo run -- -v device                       # with raw frames

cd macos
swift build -c release
.build/release/StickTracker --selftest       # protocol, counting, history, achievements
.build/release/StickTracker --snapshot out/  # render the UI to PNGs with demo data (--full, --stress)
```

`scripts/package-app.sh` builds the universal `StickTracker-macos.zip` for a release. It is signed ad-hoc, so no
personal certificate ends up in public files. Releases are built by GitHub Actions when you push a `v*` tag. The workflow builds Linux x86_64/ARM64, Windows x64 and
universal macOS binaries, then publishes them with `SHA256SUMS.txt`.

## 🤝 Contributing

Issues and pull requests are welcome. Especially useful:
- Reports from **other ILUMA models**. Please include the output of `iqos_cli -v device --json` with the holder docked,
  and say whether `stickCounter` grows by one per stick.
- Testing on **Linux and Windows** (USB, Bluetooth, the tray app).
- Localizing the macOS app (it is in English).

## ⚠️ Disclaimer

This is an independent, unofficial project. It is not affiliated with, endorsed by, or connected to Philip Morris
International. IQOS and ILUMA are trademarks of their respective owners. Use at your own risk and without warranty.
Stick counting and `device`/`sync` only send read commands. The device-control commands change settings on the
device, as described in each command.

Tobacco and nicotine products are harmful. This tool is meant to help you see and reduce your consumption.

## 📄 License

[GPL-3.0](LICENSE). Device control is built on [V-VX/iqos](https://github.com/V-VX/iqos) (GPL-3.0). Thanks to its
authors and to [hauntedfail/iqos_cli](https://github.com/hauntedfail/iqos_cli) for documenting the protocol and the USB transport.
