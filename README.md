# Daily Updater

Daily Updater keeps programs from GitHub up to date by itself, on Windows, Linux and Android. Three times a day (8 AM, 12 PM and 8 PM) it installs the newest versions and pops up a notification that names each update. When you plug in your Android phone, it updates the phone's apps right away.

Out of the box it follows the programs and apps of Josh (jhdrummer3) and Carol (carol-weeks). You can change that in its settings file.

Every time it runs, Daily Updater works out what machine it is on: the system and its version, the processor, and on Linux whether there is Nix. The report starts with that line. Each version only gets the files made for its own system: the Windows version takes only Windows installers and Windows zips, the Linux version only Linux builds, and the phone only Android apps. Daily Updater does not support Mac. When two accounts have the same program (like Open World or Arrow Shooter), the one with the newest release is used.

## Download

### Windows

1. Download [install-windows.cmd](https://github.com/jhdrummer3/daily-updater/releases/latest/download/install-windows.cmd) and double-click it. No administrator rights are needed.
2. That's it. It runs every day at 8 in the morning, 12 noon and 8 in the evening, or soon after the computer starts if it was off then.

What it does on Windows:
- The first run installs every program from the followed accounts. Every run after that updates them to the newest version.
- Every program whose newest release has a Windows installer (`...Setup.exe`) is installed quietly. A Windows zip (`...-Windows.zip`) is unpacked into your Programs folder, with a Start menu shortcut.
- If you plug in an Android phone with USB debugging on, the newest APK of every app goes on it. The first time, Daily Updater downloads Google's adb tool (about 7 MB). Some phones also need their maker's USB driver on Windows.
- A notification tells you when something was updated or went wrong.

Also in the [latest release](https://github.com/jhdrummer3/daily-updater/releases/latest):
- `run-now-windows.cmd` runs it now and shows the report.
- `remove-windows.cmd` turns it off. Your programs stay installed.

Your settings are in `%APPDATA%\DailyUpdater\programs.conf`, and the last report is in `%LOCALAPPDATA%\DailyUpdater\last-run.txt`.

### Android

1. On your phone, download [DailyUpdater.apk](https://github.com/jhdrummer3/daily-updater/releases/latest/download/DailyUpdater.apk) and open it. If Android asks, allow your browser to install apps. It needs Android 8 or newer.
2. Open Daily Updater and press **Allow installing apps**, then turn on "Allow from this source" and go back.
3. Press **Check and update now**. After that it checks once a day by itself, on Wi-Fi.

What it does on Android:
- The first check installs every app from the followed GitHub accounts. After that, each check updates them to the newest version and adds new apps. Turn off "Also install apps I don't have yet" to only update the apps already on the phone.
- It reads only a few kilobytes of each app on GitHub to see if it is newer, so it doesn't use much data. The whole app downloads only when there is an update.
- Android asks you to confirm an update the first time Daily Updater updates an app. After that, on Android 12 and newer, it can update that app by itself.
- An app signed with a different key than the copy on your phone is skipped, never removed.
- Everything works with TalkBack.

### Linux

Run this in a terminal:

    curl -fsSL https://raw.githubusercontent.com/jhdrummer3/daily-updater/main/get-daily-updater.sh | bash

It needs git and systemd. adb (package android-tools) is needed only for the phone. Nothing is installed for other users, and no root is needed.

If you set up Daily Updater on Linux before version 1.4.0, run that line once more. Older versions could not start their daily run on most Linux systems other than NixOS. From 1.4.0 on, Daily Updater fixes its own setup whenever it updates itself.

What it does on Linux:
- The first run downloads and installs every program from the followed accounts (`linux-owners`). Every run after that updates them to the newest version from GitHub. Programs with no Linux version are skipped.
- It works out how each program installs, in this order: the program's own Linux build script (`scripts/build-linux.sh`), a ready-made Linux download from its newest release (like Arrow Shooter's `ArrowShooter-Linux.tar.gz`), then its install script or Nix build where you have Nix. On NixOS the Nix build comes before ready-made downloads, which often cannot find their libraries there.
- Programs it downloads itself always follow GitHub exactly, in `~/.local/share/daily-updater/programs`.
- It reads releases from the GitHub website, so it works without a GitHub login. (Without a login, GitHub's API answers only 60 questions an hour.)
- Ready-made downloads go in `~/.local/share/daily-updater/apps`, with a command in `~/.local/bin` and a menu entry.
- Folders you already have can be kept up to date too (`computer` lines), including Nix builds.
- Android phone apps work the same as on Windows.

New to the terminal? [HOW-TO-RUN.txt](HOW-TO-RUN.txt) explains step by step how to run Daily Updater, or any shell script. If your terminal says `daily-updater` is not found, type `~/.local/bin/daily-updater` instead.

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
- `linux-owners`: GitHub accounts whose programs are installed (Linux).
- `repo`: one more repo to download and install, and how (Linux).
- `android-owners`: GitHub accounts whose Android apps go on your phone.
- `phone-usb`: only update this phone. Leave it empty for any phone.
- `never`: names that are never installed.

## What it never does

- It never uninstalls a program, from the computer or the phone.
- It never changes a folder with unsaved changes, or one with its own commits that are not on GitHub (Linux).
- It never runs a system update, and never needs administrator or root rights.
- If an install fails, the old version stays, and it is tried again on the next run.
- Copies of someone else's repo (forks) are skipped, so each app comes from its own repo.

## Files

- `daily-updater.sh`, `phone-watcher.sh`, `install.sh`, `get-daily-updater.sh`: the Linux version.
- `windows/daily-updater.ps1` and the `.cmd` files: the Windows version.
- `android/`: the Android app. Build it with `cd android && nix-shell sdk.nix --run ./build.sh`.
- `programs.conf`: the starter settings.

## License

Owners: Joshua Hildebrand (jhdrummer3) and Carol Weeks (carol-weeks). GNU Affero General Public License v3.0 or later (see LICENSE).
