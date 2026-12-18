#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Phone watcher: when the phone is plugged in by USB (with USB debugging on),
# update all its apps right away with "daily-updater.sh --phone-only".
# It runs in the background as the user service daily-updater-phone.service.
# It only asks adb which phones are connected, every few seconds; it changes
# nothing on the computer.
set -uo pipefail
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
CONF=${DAILY_UPDATER_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/daily-updater/programs.conf}
[ -f "$CONF" ] || CONF=$HERE/programs.conf
EVERY=${PHONE_WATCH_SECONDS:-5}

serial() { awk '$1 == "phone-usb" {print $2}' "$CONF"; }
connected() {
  # Every phone on USB that allows debugging. Wi-Fi ones have a ":" in the name.
  adb devices 2>/dev/null | awk 'NR>1 && $2=="device" && $1 !~ /:/ {print $1}'
}

adb start-server >/dev/null 2>&1
before=$(connected)
echo "Phone watcher started. Phones connected now: ${before:-none}."
while :; do
  sleep "$EVERY"
  now=$(connected)
  want=$(serial)
  for s in $now; do
    grep -qx "$s" <<<"$before" && continue
    # A phone was just plugged in. Only the phone named in programs.conf,
    # unless none is named there.
    if [ -n "$want" ] && [ "$s" != "$want" ]; then
      echo "Phone $s was plugged in, but it is not the phone in programs.conf. Left alone."
      continue
    fi
    echo "Phone $s was plugged in. Updating its apps."
    "$HERE/daily-updater.sh" --phone-only
    now=$(connected)
  done
  before=$now
done
