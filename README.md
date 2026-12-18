# Daily Updater

Daily Updater keeps programs from GitHub up to date by itself, on Windows and Linux. Once a day it installs the newest versions. When you plug in your Android phone, it updates the phone's apps right away.

Out of the box it follows the programs and apps of Josh (jhdrummer3) and Carol (carol-weeks). You can change that in its settings file.

## Download

### Windows

1. Download [install-windows.cmd](https://github.com/jhdrummer3/daily-updater/releases/latest/download/install-windows.cmd) and double-click it. No administrator rights are needed.
2. That's it. It runs every day at 10 in the morning, or soon after the computer starts if it was off then.

What it does on Windows:
- Every program whose newest release has a Windows installer (`...Setup.exe`) is installed quietly. A Windows zip (`...-Windows.zip`) is unpacked into your Programs folder, with a Start menu shortcut.
- If you plug in an Android phone with USB debugging on, the newest APK of every app goes on it. The first time, Daily Updater downloads Google's adb tool (about 7 MB). Some phones also need their maker's USB driver on Windows.
- A notification tells you when something was updated or went wrong.

Also in the [latest release](https://github.com/jhdrummer3/daily-updater/releases/latest):
- `run-now-windows.cmd` runs it now and shows the report.
- `remove-windows.cmd` turns it off. Your programs stay installed.

Your settings are in `%APPDATA%\DailyUpdater\programs.conf`, and the last report is in `%LOCALAPPDATA%\DailyUpdater\last-run.txt`.

### Linux

Run this in a terminal:

    curl -fsSL https://raw.githubusercontent.com/jhdrummer3/daily-updater/main/get-daily-updater.sh | bash

It needs git and systemd. adb (package android-tools) is needed only for the phone. Nothing is installed for other users, and no root is needed.

What it does on Linux:
- For each `repo` line in the settings, it downloads that repo the first time, then gets its newest code and runs its install script. Out of the box that is Sona Computer Academy.
- Folders you already have can be kept up to date too (`computer` lines), including Nix builds.
- Android phone apps work the same as on Windows.

Commands:
- Run it now: `daily-updater`
- See what it would do, without changing anything: `daily-updater --check`
- Reinstall every program: `daily-updater --all`
- Skip the phone: `daily-updater --no-phone`
- Only update the phone: `daily-updater --phone-only`
- Turn it off: `~/.local/share/daily-updater/app/install.sh remove`

Your settings are in `~/.config/daily-updater/programs.conf`, and the last report is in `~/.local/state/daily-updater/last-run.txt`.

## Settings

The settings file explains every line. In short:
- `windows-owners`: GitHub accounts whose Windows programs are installed (Windows).
- `repo`: one repo to download and install, and how (Linux).
- `android-owners`: GitHub accounts whose Android apps go on your phone.
- `phone-usb`: only update this phone. Leave it empty for any phone.
- `never`: names that are never installed.

## What it never does

- It never uninstalls a program, from the computer or the phone.
- It never changes a folder with unsaved changes, or one with its own commits that are not on GitHub (Linux).
- It never runs a system update, and never needs administrator or root rights.
- If an install fails, the old version stays.
- Copies of someone else's repo (forks) are skipped, so each app comes from its own repo.

## Files

- `daily-updater.sh`, `phone-watcher.sh`, `install.sh`, `get-daily-updater.sh`: the Linux version.
- `windows/daily-updater.ps1` and the `.cmd` files: the Windows version.
- `programs.conf`: the starter settings.

## License

GNU Affero General Public License v3.0 or later.
