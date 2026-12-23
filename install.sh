#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Set up Daily Updater for this user: a timer (8 AM, 12 PM, 8 PM), a phone watcher that
# updates the phone's apps when it is plugged in, and the command
# "daily-updater" for running it by hand. No administrator needed.
#   ./install.sh          set it up (or update the setup)
#   ./install.sh remove   take the timer and command away again
#   ./install.sh quiet    only rewrite the timer files (Daily Updater does
#                         this itself after it updates itself)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
UNITS=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
BIN=$HOME/.local/bin

if [ "${1:-}" = remove ]; then
  systemctl --user disable --now daily-updater.timer daily-updater-phone.service 2>/dev/null || true
  rm -f "$UNITS/daily-updater.service" "$UNITS/daily-updater.timer" "$UNITS/daily-updater-phone.service" "$BIN/daily-updater"
  systemctl --user daemon-reload
  echo "Daily Updater is turned off. Your programs stay installed."
  exit 0
fi

mkdir -p "$UNITS" "$BIN"
# The programs it needs (bash, git, curl, python3, adb, nix) can be in any of
# these places: the usual Linux ones, the user's own, and Nix and NixOS ones.
# Without /usr/bin and /bin the daily run could not even start on Ubuntu,
# Debian, Fedora or Mint.
RUNPATH=$HOME/.local/bin:$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/etc/profiles/per-user/$USER/bin:/run/wrappers/bin:/run/current-system/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ln -sfn "$HERE/daily-updater.sh" "$BIN/daily-updater"
CONFDIR=${XDG_CONFIG_HOME:-$HOME/.config}/daily-updater
if [ ! -f "$CONFDIR/programs.conf" ]; then
  mkdir -p "$CONFDIR"
  cp "$HERE/programs.conf" "$CONFDIR/programs.conf"
  echo "Your settings are in $CONFDIR/programs.conf. Change them any time."
fi

cat > "$UNITS/daily-updater.service" <<EOF
[Unit]
Description=Daily Updater: newest versions of Josh's and Carol's programs
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$HERE/daily-updater.sh
Environment=PATH=$RUNPATH
Nice=10
IOSchedulingClass=idle
TimeoutStartSec=3h
EOF

cat > "$UNITS/daily-updater.timer" <<EOF
[Unit]
Description=Run Daily Updater three times a day (8 AM, 12 PM and 8 PM)

[Timer]
OnCalendar=*-*-* 08,12,20:00:00
Persistent=true
RandomizedDelaySec=10min

[Install]
WantedBy=timers.target
EOF

cat > "$UNITS/daily-updater-phone.service" <<EOF
[Unit]
Description=Daily Updater phone watcher: update the phone's apps when it is plugged in

[Service]
ExecStart=$HERE/phone-watcher.sh
Environment=PATH=$RUNPATH
Restart=always
RestartSec=30
Nice=10

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now daily-updater.timer
# A quiet run (from Daily Updater updating itself) stops here. It starts the
# phone watcher only when it is not running, so a phone update is not cut off.
if [ "${1:-}" = quiet ]; then
  systemctl --user enable daily-updater-phone.service
  systemctl --user is-active -q daily-updater-phone.service || systemctl --user restart daily-updater-phone.service
  exit 0
fi
systemctl --user enable daily-updater-phone.service
systemctl --user restart daily-updater-phone.service
echo "Daily Updater is set up. It runs every day at 10 in the morning,"
echo "or soon after you log in if the computer was off then."
echo "When you plug in your phone with USB debugging on, its apps update right away."
echo "Run it now with: daily-updater"
echo "See the last report with: cat ~/.local/state/daily-updater/last-run.txt"
