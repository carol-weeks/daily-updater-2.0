# Daily Updater

Once a day, Daily Updater gets the newest versions of Josh's and Carol's programs from GitHub. It installs each one the same way it is already installed on the computer, then puts new Android releases on the phone.

## What it does

1. For every program folder listed in `programs.conf`, it downloads the newest code from GitHub.
2. When a program has new code, it reinstalls it the way it is set up:
   - Nix profile programs (Sona Computer Academy, Sona Clock Chimes) are built and replaced in the Nix profile.
   - Programs with their own install script (Arrow Shooter, UEFI Settings, USB Utility) run that script.
   - Open World is rebuilt into `~/open-world/result`, which its menu entry uses.
   - When any of Carol's programs in `~/carol` changes, her combined `carol-programs` package is rebuilt.
3. It reports brand-new repos on jhdrummer3, carol-weeks and sona-groop. They need an install recipe, so it doesn't install them on its own.
4. For each app whose newest GitHub release has an APK, it installs that APK on the phone, over USB or Wi-Fi debugging. Saved data is kept. APK copies go to `~/carol/android-apps` (Carol's) or the Desktop (Josh's). If the phone is off, it tries again the next day. Forks (copies of someone else's repo) are skipped, so each app comes from its own repo.
5. Plug in the phone with USB debugging on, and its apps update right away. A small background watcher (`phone-watcher.sh`, the user service `daily-updater-phone`) notices the phone and runs `daily-updater --phone-only`. A notification says when it starts, and another when it is done.

## What it never does

- It never removes a program, from the computer or the phone.
- It never changes a folder that has unsaved changes or its own commits that are not on GitHub.
- It never runs a Sona system update. Sona has its own daily update (`sona-auto-update`).
- It never installs anything on the `never` list in `programs.conf`.
- If a build fails, the old version stays installed.

## Set it up

    ./install.sh

It runs every day at 10 in the morning, or soon after login if the computer was off then. The run is quiet. When something was updated or went wrong, a desktop notification says so.

## Use it

- Run it now: `daily-updater`
- See what it would do, without changing anything: `daily-updater --check`
- Reinstall every program: `daily-updater --all`
- Skip the phone: `daily-updater --no-phone`
- Only update the phone: `daily-updater --phone-only`
- Last report: `~/.local/state/daily-updater/last-run.txt`
- Full log: `~/.local/state/daily-updater/log.txt`
- Turn it off: `./install.sh remove`

To add or remove a program, edit `programs.conf`. It explains each kind of line.

## License

GNU Affero General Public License v3.0 or later.
