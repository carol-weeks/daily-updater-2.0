#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Set up Daily Updater for this user: a daily timer, and the command
# "daily-updater" for running it by hand. No administrator needed.
#   ./install.sh          set it up (or update the setup)
#   ./install.sh remove   take the timer and command away again
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
UNITS=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
BIN=$HOME/.local/bin

if [ "${1:-}" = remove ]; then
  systemctl --user disable --now daily-updater.timer 2>/dev/null || true
  rm -f "$UNITS/daily-updater.service" "$UNITS/daily-updater.timer" "$BIN/daily-updater"
  systemctl --user daemon-reload
  echo "Daily Updater is turned off. Your programs stay installed."
  exit 0
fi

mkdir -p "$UNITS" "$BIN"
ln -sfn "$HERE/daily-updater.sh" "$BIN/daily-updater"

cat > "$UNITS/daily-updater.service" <<EOF
[Unit]
Description=Daily Updater: newest versions of Josh's and Carol's programs
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$HERE/daily-updater.sh
Environment=PATH=$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/wrappers/bin:/run/current-system/sw/bin
Nice=10
IOSchedulingClass=idle
TimeoutStartSec=3h
EOF

cat > "$UNITS/daily-updater.timer" <<EOF
[Unit]
Description=Run Daily Updater once a day

[Timer]
OnCalendar=*-*-* 10:00:00
Persistent=true
RandomizedDelaySec=10min

[Install]
WantedBy=timers.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now daily-updater.timer
echo "Daily Updater is set up. It runs every day at 10 in the morning,"
echo "or soon after you log in if the computer was off then."
echo "Run it now with: daily-updater"
echo "See the last report with: cat ~/.local/state/daily-updater/last-run.txt"
