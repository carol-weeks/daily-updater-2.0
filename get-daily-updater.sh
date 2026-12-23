#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Download and set up Daily Updater on Linux, for your user only:
#   curl -fsSL https://raw.githubusercontent.com/jhdrummer3/daily-updater/main/get-daily-updater.sh | bash
# It needs git. adb is needed only for updating an Android phone.
set -euo pipefail
DIR=${XDG_DATA_HOME:-$HOME/.local/share}/daily-updater/app
command -v git >/dev/null || { echo "Error: git is missing. Install git and try again."; exit 1; }
command -v systemctl >/dev/null || { echo "Error: this needs a Linux with systemd."; exit 1; }
if [ -d "$DIR/.git" ]; then
  echo "Daily Updater is already here. Getting the newest version."
  git -C "$DIR" pull --ff-only --quiet
else
  echo "Downloading Daily Updater."
  mkdir -p "$(dirname "$DIR")"
  git clone --quiet https://github.com/jhdrummer3/daily-updater.git "$DIR"
fi
bash "$DIR/install.sh"
command -v adb >/dev/null || echo "Note: adb is not installed, so the phone part is off. Install android-tools (or adb) to turn it on."
