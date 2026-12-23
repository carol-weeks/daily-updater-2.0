#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Daily Updater: gets the newest versions of Josh's and Carol's programs from
# GitHub and installs them the way they are already installed on this computer,
# then puts new Android releases on the phone.
#
#   daily-updater.sh             normal run (the timer does this at 8 AM, 12 PM and 8 PM)
#   daily-updater.sh --check     only look: say what would be updated, change nothing
#   daily-updater.sh --all       reinstall every computer program, changed or not
#   daily-updater.sh --no-phone  skip the phone this time
#   daily-updater.sh --phone-only  only update the apps on the phone (used when it is plugged in)
#
# It never removes a program, never touches a folder with unsaved changes or
# its own commits, and never runs a Sona system update (Sona does that itself).
set -uo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
CONF=${DAILY_UPDATER_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/daily-updater/programs.conf}
[ -f "$CONF" ] || CONF=$HERE/programs.conf
SRC=${XDG_DATA_HOME:-$HOME/.local/share}/daily-updater/programs
# Where get-daily-updater.sh puts Daily Updater itself. That copy always
# follows GitHub, so it can never get stuck on an old version.
OWNAPP=${XDG_DATA_HOME:-$HOME/.local/share}/daily-updater/app
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/daily-updater
LOG=$STATE/log.txt
CHECK=0 ALL=0 PHONE=1 PHONEONLY=0
for a in "$@"; do
  case $a in
    --check) CHECK=1 ;;
    --all) ALL=1 ;;
    --no-phone) PHONE=0 ;;
    --phone-only) PHONEONLY=1; PHONE=1 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done

case "$(uname -s)" in
  Linux) ;;
  Darwin) echo "Daily Updater does not support Mac."; exit 1 ;;
  MINGW*|MSYS*|CYGWIN*) echo "This is the Linux version. On Windows, use install-windows.cmd from the GitHub release page."; exit 1 ;;
  *) echo "This is the Linux version, and this computer is $(uname -s). Daily Updater runs on Linux and Windows."; exit 1 ;;
esac

mkdir -p "$STATE"
if [ -n "${DAILY_UPDATER_RESTARTED:-}" ] && { : >&9; } 2>/dev/null; then
  :   # the new version after a self-update: it still holds the lock
else
exec 9>"$STATE/lock"
if [ $PHONEONLY = 1 ]; then
  # The phone was just plugged in: wait for a running update to finish first.
  flock -w 10800 9 || { echo "Daily Updater was busy for too long."; exit 0; }
elif ! flock -n 9; then
  echo "Daily Updater is already running. Try again when it is finished."
  exit 0
fi
fi

UPDATED=() PROBLEMS=() NOTES=() TODO=()
say() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }
problem() { say "Problem: $*"; PROBLEMS+=("$*"); }
NIX="nix --extra-experimental-features nix-command"

# ---------- read the settings ----------
COMPUTER=() REPOS=() LOWNERS=() RELEASES_LINUX=() OWNERS=() WATCH=() NEVER=() PHONE_USB="" PHONE_WIFI=""
while read -r kind rest; do
  case $kind in
    ''|'#'*) ;;
    computer) COMPUTER+=("$rest") ;;
    repo) REPOS+=("$rest") ;;
    linux-owners) read -ra LOWNERS <<<"$rest" ;;
    android-owners) read -ra OWNERS <<<"$rest" ;;
    watch-owners) read -ra WATCH <<<"$rest" ;;
    never) read -ra NEVER <<<"$rest" ;;
    phone-usb) PHONE_USB=$rest ;;
    phone-wifi) PHONE_WIFI=$rest ;;
  esac
done < "$CONF"
# Your settings file is a copy made on the first day, so it does not get
# names added to the never list later. The never list that comes with Daily
# Updater always counts too.
if [ "$CONF" != "$HERE/programs.conf" ] && [ -f "$HERE/programs.conf" ]; then
  read -ra more <<<"$(awk '$1 == "never" {$1 = ""; print}' "$HERE/programs.conf")"
  NEVER+=("${more[@]}")
fi
NEVER=("${NEVER[@],,}")
# A short name for a folder, for the report.
short() { case $1 in "$SRC"/*) basename "$1" ;; *) echo "${1#$HOME/}" ;; esac; }

is_never() {
  local x n
  x=$(basename "${1%.git}" | tr 'A-Z' 'a-z')
  for n in "${NEVER[@]}"; do [ "$x" = "$n" ] && return 0; done
  return 1
}

# NixOS? (DAILY_UPDATER_NIXOS=0 or 1 overrides it, for testing.)
is_nixos() {
  local n=0
  { [ -e /etc/NIXOS ] || grep -qx 'ID=nixos' /etc/os-release 2>/dev/null; } && n=1
  [ "${DAILY_UPDATER_NIXOS:-$n}" = 1 ]
}

# What machine this is, worked out fresh on every run.
machine() {
  local os="Linux" arch nix
  [ -r /etc/os-release ] && os=$(. /etc/os-release; echo "${PRETTY_NAME:-${NAME:-Linux}}")
  arch=$(uname -m)
  if is_nixos; then nix="builds programs with Nix"; elif command -v nix-build >/dev/null; then nix="has Nix"; else nix="no Nix"; fi
  echo "$os, $arch processor, $nix"
}
MACHINE=$(machine)
say "Daily Updater started$([ $CHECK = 1 ] && echo ', check only')."
say "This computer: $MACHINE."

# ---------- step 1: newest code for each folder ----------
# Returns 0 when new code came in, 1 when nothing changed or it was skipped.
pull() {
  local d=$1 name up here there
  name=$(short "$d")
  if [ ! -e "$d/.git" ]; then
    [ "${2:-}" = quiet ] || NOTES+=("$name is not a git folder, skipped.")
    return 1
  fi
  is_never "$(git -C "$d" remote get-url origin 2>/dev/null)" && { NOTES+=("$name is on the never list, skipped."); return 1; }
  up=$(git -C "$d" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) \
    || { NOTES+=("$name has no GitHub branch to follow, skipped."); return 1; }
  if ! timeout 120 git -C "$d" fetch --quiet "${up%%/*}" 2>>"$LOG"; then
    problem "could not reach GitHub for $name."
    return 1
  fi
  here=$(git -C "$d" rev-parse HEAD); there=$(git -C "$d" rev-parse "$up")
  [ "$here" = "$there" ] && return 1
  # Folders Daily Updater downloaded itself are its own copies: they always
  # follow GitHub, even when GitHub's history was rewritten or an install
  # script changed a file in them. Before, such a copy got stuck for good.
  local own=0
  case $d in "$SRC"/*|"$OWNAPP") own=1 ;; esac
  if [ $own = 0 ] && ! git -C "$d" merge-base --is-ancestor "$here" "$there"; then
    NOTES+=("$name has its own commits that are not on GitHub, so it was left alone.")
    return 1
  fi
  if [ $own = 0 ] && [ -n "$(git -C "$d" status --porcelain --untracked-files=no)" ]; then
    NOTES+=("$name has unsaved changes, so new code was not pulled in.")
    return 1
  fi
  if [ $own = 1 ]; then
    if [ $CHECK = 1 ]; then say "$name has new code."; return 0; fi
    if git -C "$d" reset --hard --quiet "$up" 2>>"$LOG"; then
      say "$name: now has the newest code from GitHub."
      return 0
    fi
    problem "could not pull new code into $name."
    return 1
  fi
  if [ $CHECK = 1 ]; then
    say "$name has new code ($(git -C "$d" rev-list --count "$here..$there") new commits)."
    return 0
  fi
  if git -C "$d" merge --ff-only --quiet "$up" 2>>"$LOG"; then
    say "$name: pulled $(git -C "$d" rev-list --count "$here..$there") new commits."
    return 0
  fi
  problem "could not pull new code into $name."
  return 1
}

# Replace a Nix profile entry, putting the old one back if the new one fails.
profile_replace() {
  local name=$1 new=$2 old
  old=$($NIX profile list --json 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin).get("elements", {})
e = d.get(sys.argv[1]) if isinstance(d, dict) else None
print(" ".join(e.get("storePaths", [])) if e else "")' "$name")
  $NIX profile remove "$name" >/dev/null 2>&1
  if $NIX profile add $new >>"$LOG" 2>&1 || $NIX profile install $new >>"$LOG" 2>&1; then
    return 0
  fi
  [ -n "$old" ] && { $NIX profile add $old >/dev/null 2>&1 || $NIX profile install $old >/dev/null 2>&1; }
  return 1
}

# Returns 1 when the install failed, so it is tried again on the next run.
install_one() {
  local d=$1 how=$2 arg=${3:-} name=$(short "$1") out
  [ $CHECK = 1 ] && { say "$name would be reinstalled ($how)."; return 0; }
  case $how in
    nix-profile)
      if out=$(nix-build -Q "$d" --no-out-link 2>>"$LOG") && profile_replace "$arg" "$out"; then
        UPDATED+=("$arg")
        say "$arg installed."
      else problem "$arg did not build or install; the old version is still there."; return 1; fi ;;
    script)
      if (cd "$d" && bash "$arg") >>"$LOG" 2>&1; then
        UPDATED+=("$name")
        say "$name installed with $arg."
      else problem "$name: its install script failed; see the log."; return 1; fi ;;
    nix-flake)
      if out=$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths "path:$d" 2>>"$LOG" | tail -1) \
         && [ -n "$out" ] && profile_replace "$arg" "$out"; then
        UPDATED+=("$arg")
        say "$arg installed."
      else problem "$arg did not build or install; the old version is still there."; return 1; fi ;;
    result)
      if nix-build -Q "$d" -o "$d/result" >>"$LOG" 2>&1; then
        UPDATED+=("$name")
        say "$name built."
      else problem "$name did not build; the old version is still there."; return 1; fi ;;
  esac
  return 0
}

gh_json() {
  # A public GitHub API call; uses the gh login when it works, else no login.
  gh api "$1" 2>/dev/null || curl -fsSL --retry 2 -H 'Accept: application/vnd.github+json' "https://api.github.com/$1" 2>/dev/null
}

# Every repo of an account that is its own (not a fork), one per line.
# The GitHub API first; its website when the API says to slow down.
own_repos() {
  local o=$1 page names
  for page in 1 2 3 4 5; do
    names=$(gh_json "users/$o/repos?per_page=100&page=$page" | python3 -c '
import json, sys
try: print("\n".join(r["full_name"] for r in json.load(sys.stdin) if not r.get("fork")))
except Exception: sys.exit(1)') || break
    [ -z "$names" ] && return 0
    printf '%s\n' "$names"
    [ "$(printf '%s\n' "$names" | wc -l)" -lt 100 ] && return 0
  done
  [ "$page" -gt 1 ] && return 0
  for page in $(seq 1 20); do
    names=$(curl -fsSL "https://github.com/$o?tab=repositories&type=source&page=$page" 2>/dev/null \
      | grep -o "href=\"/$o/[A-Za-z0-9._-]*\"[^>]*itemprop=\"name codeRepository\"" | sed -E "s|href=\"/([^\"]*)\".*|\1|")
    [ -z "$names" ] && break
    printf '%s\n' "$names"
    [ "$(printf '%s\n' "$names" | wc -l)" -lt 30 ] && break
  done
}

# The newest release's tag of a repo, from the website (no API needed).
latest_tag() {
  curl -sIL -o /dev/null -w '%{url_effective}' --max-time 20 "https://github.com/$1/releases/latest" 2>/dev/null \
    | sed -n 's|.*/releases/tag/\([^/?#]*\).*|\1|p'
}
# Is version $1 newer than version $2? (v1.5.1 is newer than v1.5.0)
newer() {
  local a=${1#[vV]} b=${2#[vV]}
  [ "$a" != "$b" ] && [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" = "$a" ]
}
# The ready-made Linux download in a release, for this computer's processor:
# prints "NAME URL", or nothing. Windows, Mac and Android files are never used.
linux_asset() {
  local full=$1 tag=$2 m line low
  m=$(uname -m)
  curl -fsSL --max-time 30 "https://github.com/$full/releases/expanded_assets/$tag" 2>/dev/null \
    | grep -o 'href="/[^"]*/releases/download/[^"]*"' | sed 's|href="||; s|"$||' | while read -r line; do
      low=$(basename "$line" | tr 'A-Z' 'a-z')
      case $low in *windows*|*win32*|*win64*|*.exe|*.msi|*mac*|*darwin*|*osx*|*.dmg|*.apk|*source*|*-src*) continue ;; esac
      case $low in *.appimage) ;; *linux*.tar.gz|*linux*.tgz|*linux*.tar.xz|*linux*.zip) ;; *) continue ;; esac
      case $low in
        *aarch64*|*arm64*) [ "$m" = aarch64 ] || continue ;;
        *x86_64*|*amd64*|*x64*) [ "$m" = x86_64 ] || continue ;;
        *) [ "$m" = x86_64 ] || continue ;;   # no processor named: these are built for x86_64
      esac
      echo "$(basename "$line") https://github.com$line"
      break
    done
}

# Install a ready-made Linux download: unpack it into its own folder, and add
# a command and a menu entry.
APPS=${XDG_DATA_HOME:-$HOME/.local/share}/daily-updater/apps
install_release() {
  local full=$1 tag=$2 asset=$3 url=$4 name tmp x exe want title cat
  name=$(basename "$full")
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/daily-updater.XXXXXX")
  if ! curl -fsSL --retry 3 -o "$tmp/$asset" "$url"; then rm -rf "$tmp"; return 1; fi
  x=$tmp/unpacked; mkdir -p "$x"
  case $asset in
    *.AppImage|*.appimage) cp "$tmp/$asset" "$x/$name.AppImage"; chmod +x "$x/$name.AppImage" ;;
    *.zip) unzip -q "$tmp/$asset" -d "$x" || { rm -rf "$tmp"; return 1; } ;;
    *) tar xf "$tmp/$asset" -C "$x" || { rm -rf "$tmp"; return 1; } ;;
  esac
  # One folder inside: use that folder.
  if [ "$(ls -A "$x" | wc -l)" = 1 ] && [ -d "$x/$(ls -A "$x")" ]; then x="$x/$(ls -A "$x")"; fi
  want=$(echo "$name" | tr -dc 'A-Za-z0-9' | tr 'A-Z' 'a-z')
  exe=""
  while read -r f; do
    [ -n "$exe" ] || exe=$f
    [ "$(basename "$f" | sed 's/\.[Aa]pp[Ii]mage$//' | tr -dc 'A-Za-z0-9' | tr 'A-Z' 'a-z')" = "$want" ] && { exe=$f; break; }
  done < <(find "$x" -maxdepth 2 -type f -perm -u+x ! -name '*.sh' ! -name '*.so*' | sort)
  # No ready-made program inside, but a GTK program started by gjs (like
  # many of these): install it with a small start file.
  if [ -z "$exe" ] && [ -f "$x/linux/main.js" ]; then
    command -v gjs >/dev/null || { rm -rf "$tmp"; return 3; }
    printf '#!/bin/sh\nexec gjs "%s/linux/main.js" "$@"\n' "$APPS/$name" > "$x/start-$name"
    chmod +x "$x/start-$name"
    exe=$x/start-$name
  fi
  if [ -z "$exe" ]; then rm -rf "$tmp"; return 2; fi
  rm -rf "$APPS/$name"; mkdir -p "$APPS" "$HOME/.local/bin" "$DATAHOME/applications"
  mv "$x" "$APPS/$name"
  exe=$APPS/$name/${exe#$x/}
  ln -sfn "$exe" "$HOME/.local/bin/$name"
  title=$(echo "$name" | sed 's/-/ /g; s/\b\(.\)/\u\1/g')
  case $name in *game*|*shooter*|*rescue*|*adventure*|*quiz*|*arcade*|*dash*|*mystery*|*scramble*|*heroes*|*pals*|*fantasy*|*world*) cat="Game;" ;; *) cat="Utility;" ;; esac
  icon=""
  # The program's own menu entry and icon, when it has them.
  local own; own=$(find "$APPS/$name" -maxdepth 2 -name '*.desktop' | head -1)
  if [ -n "$own" ]; then
    t=$(sed -n 's/^Name=//p' "$own" | head -1); [ -n "$t" ] && title=$t
    t=$(sed -n 's/^Categories=//p' "$own" | head -1); [ -n "$t" ] && cat=$t
  fi
  t=$(find "$APPS/$name" -maxdepth 2 \( -name '*.svg' -o -name '*.png' \) ! -path '*/sounds/*' | head -1); [ -n "$t" ] && icon=$t
  printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\nPath=%s\nTerminal=false\nCategories=%s\n' \
    "$title" "$exe" "$(dirname "$exe")" "$cat" > "$DATAHOME/applications/daily-updater-$name.desktop"
  [ -n "$icon" ] && echo "Icon=$icon" >> "$DATAHOME/applications/daily-updater-$name.desktop"
  rm -rf "$tmp"
}
DATAHOME=${XDG_DATA_HOME:-$HOME/.local/share}

# How a repo installs on Linux, worked out from the files it has.
# Prints "HOW ARG", "none" when it has no Linux installer, or "error" when
# GitHub could not be reached (then it is asked again next time).
how_to_install() {
  local full=$1 raw="https://raw.githubusercontent.com/$1/HEAD" f code
  has() {
    code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 20 "$raw/$1" 2>/dev/null)
    case $code in 200) return 0 ;; 404) return 1 ;; *) echo error; return 2 ;; esac
  }
  needs_nix() { curl -fsSL --max-time 20 "$raw/$1" 2>/dev/null | grep -q 'nix-build\|nix build\|nix-shell'; }
  local tag; tag=$(latest_tag "$full")
  release() { [ -n "$tag" ] && [ -n "$(linux_asset "$full" "$tag")" ]; }
  # A ready-made Linux download is used first, except on NixOS, where such
  # programs often cannot find their libraries; there the source comes first.
  # scripts/build-linux.sh is a Linux installer that works with or without Nix.
  has scripts/build-linux.sh; case $? in 0) echo "script scripts/build-linux.sh"; return ;; 2) return ;; esac
  if ! is_nixos && release; then echo "release-linux"; return; fi
  for f in install-local.sh sona/install-local.sh; do
    has "$f"; case $? in
      0) if command -v nix-build >/dev/null || ! needs_nix "$f"; then echo "script $f"; return; fi ;;
      2) return ;;
    esac
  done
  if command -v nix-build >/dev/null; then
    has default.nix; case $? in 0) echo "nix-profile $(basename "$full")"; return ;; 2) return ;; esac
  fi
  if is_nixos && release; then echo "release-linux"; return; fi
  echo none
}

notify() {
  [ $CHECK = 0 ] && [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v notify-send >/dev/null \
    && notify-send -a "Daily Updater" "$1" "${2:-}" 2>/dev/null || true
}

CAROL_CHANGED=0 CAROL_SEEN=0 CAROL_NAMES=()
# Daily Updater updates itself first, on every run (also phone-only runs),
# so every computer always runs the newest version.
if [ -z "${DAILY_UPDATER_RESTARTED:-}" ] && [ -e "$HERE/.git" ] && pull "$HERE" quiet && [ $CHECK = 0 ]; then
  # Write the timer files again (they may have been fixed too), then go on
  # with the new version, so its fixes count from this run on.
  UNITS=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
  if grep -qxF "ExecStart=$HERE/daily-updater.sh" "$UNITS/daily-updater.service" 2>/dev/null; then
    bash "$HERE/install.sh" quiet >>"$LOG" 2>&1 || problem "could not set up the new timer files; see the log."
  fi
  say "Daily Updater updated itself. Starting the new version."
  DAILY_UPDATER_RESTARTED=1 exec "$HERE/daily-updater.sh" "$@"
fi
[ -n "${DAILY_UPDATER_RESTARTED:-}" ] && [ $CHECK = 0 ] && UPDATED+=("Daily Updater itself")
if [ $PHONEONLY = 0 ]; then
# "linux-owners": every program on those accounts. The first run downloads
# and installs them all; later runs update them. Which installer a repo has
# is remembered (repos without one are looked at again after a week).
if [ ${#LOWNERS[@]} -gt 0 ]; then
  say "Looking for programs on ${LOWNERS[*]}."
  METHODS=$STATE/linux-methods.txt
  touch "$METHODS"
  today=$(( $(date +%s) / 86400 ))
  seen=" "
  for line in "${COMPUTER[@]}" "${REPOS[@]}"; do
    read -r p _ <<<"$line"; p=${p/#\~/$HOME}
    for d in $p; do
      u=$(git -C "$d" remote get-url origin 2>/dev/null) || u=$p
      seen="$seen$(basename "${u%.git}") "
    done
  done
  # Every program on the accounts. The same program on two accounts: the one
  # with the newest release wins (the first account when they are equal).
  declare -A CAND=()
  ORDER=()
  for o in "${LOWNERS[@]}"; do
    for full in $(own_repos "$o"); do
      name=$(basename "$full")
      is_never "$full" && continue
      [ "$name" = daily-updater ] && continue  # Daily Updater keeps itself up to date
      [[ $seen == *" $name "* ]] && continue   # a folder you already have
      [ -z "${CAND[$name]:-}" ] && ORDER+=("$name")
      CAND[$name]="${CAND[$name]:-}$full "
    done
  done
  for name in "${ORDER[@]}"; do
    read -ra all <<<"${CAND[$name]}"
    full=${all[0]}
    if [ ${#all[@]} -gt 1 ]; then
      besttag=$(latest_tag "$full")
      for f in "${all[@]:1}"; do
        t=$(latest_tag "$f")
        if [ -n "$t" ] && { [ -z "$besttag" ] || newer "$t" "$besttag"; }; then full=$f; besttag=$t; fi
      done
    fi
    cached=$(grep -m1 "^$full " "$METHODS")
    read -r _ day how arg <<<"$cached"
    if [ -z "$cached" ] || { [ "$how" = none ] && [ $((today - day)) -ge 7 ]; }; then
      found=$(how_to_install "$full")
      read -r how arg <<<"${found:-error}"
      if [ "$how" = error ]; then problem "could not look at $full; it is checked again next time."; continue; fi
      grep -v "^$full " "$METHODS" > "$METHODS.tmp"; mv "$METHODS.tmp" "$METHODS"
      echo "$full $today $how $arg" >> "$METHODS"
    fi
    case $how in
      none) ;;
      release-linux) RELEASES_LINUX+=("$full") ;;
      *) REPOS+=("$full $how $arg") ;;
    esac
  done
fi

# Ready-made Linux downloads: installed again whenever a newer release comes.
LREL=$STATE/linux-releases.txt
touch "$LREL"
for full in "${RELEASES_LINUX[@]}"; do
  name=$(basename "$full")
  tag=$(latest_tag "$full")
  [ -z "$tag" ] && { problem "could not reach GitHub for $full."; continue; }
  grep -qx "$full $tag" "$LREL" && [ $ALL = 0 ] && continue
  asset=$(linux_asset "$full" "$tag")
  [ -z "$asset" ] && { NOTES+=("$full $tag has no Linux download for this computer."); continue; }
  read -r aname aurl <<<"$asset"
  if [ $CHECK = 1 ]; then say "$name would be installed: $aname $tag."; continue; fi
  say "Installing $name $tag ($aname)."
  install_release "$full" "$tag" "$aname" "$aurl"; rc=$?
  case $rc in
    0|2)
      grep -v "^$full " "$LREL" > "$LREL.tmp"; mv "$LREL.tmp" "$LREL"
      echo "$full $tag" >> "$LREL"
      if [ $rc = 0 ]; then UPDATED+=("$name $tag"); say "$name $tag installed."
      else NOTES+=("$name $tag: its Linux download is not a ready-made program, so it was skipped."); fi ;;
    3) NOTES+=("$name needs gjs. Install gjs (and GTK 3), and it is installed on the next run.") ;;
    *) problem "$name $tag did not install; the old version is still there." ;;
  esac
done

# "repo" lines: download the repo the first time, then treat it like a folder.
NEWCLONES=" "
for line in "${REPOS[@]}"; do
  read -r full how arg <<<"$line"
  is_never "$full" && continue
  d=$SRC/$(basename "$full")
  if [ -d "$d/.git" ] && [ "$(git -C "$d" remote get-url origin 2>/dev/null)" != "https://github.com/$full.git" ] && [ $CHECK = 0 ]; then
    rm -rf "$d"   # a newer copy of this program is now on another account
  fi
  if [ ! -d "$d/.git" ]; then
    if [ $CHECK = 1 ]; then say "$full would be downloaded and installed."; continue; fi
    mkdir -p "$SRC"
    if git clone --quiet "https://github.com/$full.git" "$d" 2>>"$LOG"; then
      say "$full downloaded."
      NEWCLONES="$NEWCLONES$d "
    else
      problem "could not download $full."; continue
    fi
  fi
  COMPUTER+=("$d $how $arg")
done
say "Checking your program folders for new code."
RETRY=$STATE/retry.txt
touch "$RETRY"
for line in "${COMPUTER[@]}"; do
  read -r path how arg <<<"$line"
  path=${path/#\~/$HOME}
  for d in $path; do
    [ -d "$d" ] || { [ "$d" = "$path" ] && NOTES+=("$(short "$d") is missing, skipped."); continue; }
    changed=0
    quiet=""; [ "$d" != "$path" ] && quiet=quiet
    pull "$d" $quiet && changed=1
    [[ $NEWCLONES == *" $d "* ]] && changed=1
    grep -qxF "$d" "$RETRY" && changed=1   # its install failed last time
    case $how in
      carol) CAROL_SEEN=1; [ $changed = 1 ] && { CAROL_CHANGED=1; CAROL_NAMES+=("$(basename "$d")"); } ;;
      pull-only) [ $changed = 1 ] && [ $CHECK = 0 ] && UPDATED+=("$(short "$d") (code only)") ;;
      *)
        if [ $changed = 1 ] || [ $ALL = 1 ]; then
          if install_one "$d" "$how" "$arg"; then
            [ $CHECK = 0 ] && { grep -vxF "$d" "$RETRY" > "$RETRY.tmp"; mv "$RETRY.tmp" "$RETRY"; }
          else
            grep -qxF "$d" "$RETRY" || echo "$d" >> "$RETRY"
          fi
        fi ;;
    esac
  done
done

if [ $CAROL_SEEN = 1 ] && { [ $CAROL_CHANGED = 1 ] || [ $ALL = 1 ]; }; then
  if [ $CHECK = 1 ]; then
    say "Carol's programs would be reinstalled."
  elif out=$(nix-build -Q --impure "$HOME/carol/carol-programs.nix" --no-out-link 2>>"$LOG") \
       && profile_replace carol-programs "$out"; then
    # Name each of Carol's apps that changed, so the notification says which.
    if [ ${#CAROL_NAMES[@]} -gt 0 ]; then
      for n in "${CAROL_NAMES[@]}"; do UPDATED+=("Carol's $n"); done
    else
      UPDATED+=("Carol's programs")
    fi
    say "Carol's programs installed."
  else
    problem "Carol's programs did not build; the old versions are still there."
  fi
fi
fi  # end of the computer part

# ---------- step 2: brand-new repos ----------

say "Looking for brand-new repos."
KNOWN=$STATE/known-repos.txt
NOW=$STATE/known-repos.new
: > "$NOW"
for o in "${WATCH[@]}"; do
  page=1
  while :; do
    names=$(gh_json "users/$o/repos?per_page=100&page=$page" | python3 -c '
import json, sys
try: print("\n".join(r["full_name"] + (" fork" if r.get("fork") else "") for r in json.load(sys.stdin)))
except Exception: pass')
    [ -z "$names" ] && break
    printf '%s\n' "$names" >> "$NOW"
    [ "$(printf '%s\n' "$names" | wc -l)" -lt 100 ] && break
    page=$((page + 1))
  done
done
if [ ! -s "$NOW" ]; then
  # The API said to slow down: read the accounts' web pages instead.
  for o in "${WATCH[@]}"; do
    own_repos "$o" >> "$NOW"
    for page in $(seq 1 20); do
      names=$(curl -fsSL "https://github.com/$o?tab=repositories&type=fork&page=$page" 2>/dev/null \
        | grep -o "href=\"/$o/[A-Za-z0-9._-]*\"[^>]*itemprop=\"name codeRepository\"" | sed -E "s|href=\"/([^\"]*)\".*|\\1 fork|")
      [ -z "$names" ] && break
      printf '%s\n' "$names" >> "$NOW"
      [ "$(printf '%s\n' "$names" | wc -l)" -lt 30 ] && break
    done
  done
fi
# Forks are copies of someone else's repo (like Josh's copies of Carol's):
# remember them so the phone gets each app from its own repo only.
FORKS=$STATE/forks.txt
[ $CHECK = 1 ] && FORKS=$STATE/forks.check   # check only: leave the real list alone
if [ -s "$NOW" ]; then
  awk '$2 == "fork" {print $1}' "$NOW" | sort -u > "$FORKS"
  awk '{print $1}' "$NOW" | sort -u > "$NOW.tmp" && mv "$NOW.tmp" "$NOW"
fi
if [ -s "$NOW" ]; then
  if [ -f "$KNOWN" ]; then
    while read -r r; do
      is_never "$r" || NOTES+=("New repo on GitHub: $r. It is not installed yet.")
    done < <(comm -13 "$KNOWN" "$NOW")
  fi
  if [ $CHECK = 0 ]; then mv "$NOW" "$KNOWN"; REPOLIST=$KNOWN; else REPOLIST=$NOW; fi
else
  [ ${#WATCH[@]} -gt 0 ] && problem "could not get the list of repos from GitHub."
  REPOLIST=$KNOWN
fi

# ---------- step 3: the phone ----------
SERIAL=""
find_phone() {
  command -v adb >/dev/null || return 1
  local list
  list=$(adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')
  if [ -n "$PHONE_USB" ] && grep -qx "$PHONE_USB" <<<"$list"; then SERIAL=$PHONE_USB; return 0; fi
  if [ -n "$PHONE_WIFI" ]; then
    grep -qx "$PHONE_WIFI" <<<"$list" || timeout 15 adb connect "$PHONE_WIFI" >/dev/null 2>&1
    if adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}' | grep -qx "$PHONE_WIFI"; then
      SERIAL=$PHONE_WIFI; return 0
    fi
  fi
  return 1
}

ANDROID_STATE=$STATE/android-installed.txt
touch "$ANDROID_STATE"
if [ $PHONE = 1 ] && [ ${#OWNERS[@]} -gt 0 ] && [ $CHECK = 0 ] && ! command -v adb >/dev/null; then
  say "adb is not installed, so the phone part was skipped. Install android-tools (or adb) to turn it on."
elif [ $PHONE = 1 ] && [ ${#OWNERS[@]} -gt 0 ]; then
  say "Looking for new Android releases."
  # One line per app: owner/repo tag apk-name url, newest release only.
  RELEASES=$STATE/android-releases.txt
  : > "$RELEASES"
  # Each repo's newest release is read from the GitHub website, not its API:
  # without a GitHub login the API answers only 60 questions an hour, fewer
  # than there are repos, so the rest looked like they had no new apps.
  # The file list of a release is read only when its tag is new.
  APKCACHE=$STATE/android-release-cache.txt
  touch "$APKCACHE"
  for o in "${OWNERS[@]}"; do
    for r in $(grep "^$o/" "$REPOLIST" 2>/dev/null); do
      is_never "$r" && continue
      grep -qx "$r" "$FORKS" 2>/dev/null && continue
      tag=$(latest_tag "$r")
      [ -z "$tag" ] && continue          # no release
      line=$(grep -m1 "^$r $tag " "$APKCACHE")
      if [ -z "$line" ]; then
        page=$(curl -fsSL --retry 2 --max-time 30 "https://github.com/$r/releases/expanded_assets/$tag" 2>/dev/null) \
          || { problem "could not reach GitHub for $r."; continue; }
        apk=$(grep -o 'href="/[^"]*/releases/download/[^"]*\.apk"' <<<"$page" | head -1 | sed 's|href="||; s|"$||')
        if [ -n "$apk" ]; then line="$r $tag $(basename "$apk") https://github.com$apk"; else line="$r $tag -"; fi
        grep -v "^$r " "$APKCACHE" > "$APKCACHE.tmp"; mv "$APKCACHE.tmp" "$APKCACHE"
        echo "$line" >> "$APKCACHE"
      fi
      read -r _ _ apkname _ <<<"$line"
      [ "$apkname" = - ] || echo "$line" >> "$RELEASES"
    done
  done
  # The same app on two accounts: the newest release is tried first.
  python3 - "$RELEASES" <<'PY'
import re, sys
p = sys.argv[1]
rows = [l.split() for l in open(p) if l.strip()]
def key(apk):
    k = apk.lower()
    k = re.sub(r'-v?[0-9][0-9.]*\.apk$', '.apk', k)
    return re.sub(r'-debug\.apk$', '.apk', k)
def ver(tag):
    return ([int(n) for n in re.findall(r'\d+', tag)] + [0] * 6)[:6]
first = {}
for i, r in enumerate(rows):
    first.setdefault(key(r[2]), i)
rows.sort(key=lambda r: (first[key(r[2])], [-n for n in ver(r[1])]))
open(p, 'w').write(''.join(' '.join(r) + '\n' for r in rows))
PY
  # The same app on two accounts: the same APK name, with any version number left out.
  key() { echo "$1" | tr 'A-Z' 'a-z' | sed -E 's/-v?[0-9][0-9.]*\.apk$/.apk/; s/-debug\.apk$/.apk/'; }
  TODO=()
  declare -A DONE_KEY=()
  while read -r repo tag apk url; do
    k=$(key "$apk")
    if grep -qx "$repo $tag" "$ANDROID_STATE"; then DONE_KEY[$k]=1; fi
  done < "$RELEASES"
  while read -r repo tag apk url; do
    k=$(key "$apk")
    [ -n "${DONE_KEY[$k]:-}" ] && continue
    TODO+=("$repo $tag $apk $url")
  done < "$RELEASES"

  APPS=$(printf '%s\n' "${TODO[@]}" | awk 'NF {n=split($1,a,"/"); print a[n]}' | sort -u | grep -c .)
  if [ ${#TODO[@]} = 0 ]; then
    say "The phone already has every newest release."
  elif [ $CHECK = 1 ]; then
    for t in "${TODO[@]}"; do read -r repo tag apk url <<<"$t"; say "Phone would get $apk $tag from $repo."; done
  elif ! find_phone; then
    NOTES+=("The phone was not reachable, so $APPS Android apps wait for the next run. Turn on Wi-Fi debugging or plug it in.")
    say "The phone is not reachable."
  else
    say "Phone found ($SERIAL). Checking $APPS apps."
    notify "Updating $APPS apps on your phone" "Please keep the phone connected until Daily Updater says it is done."
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/daily-updater.XXXXXX")
    declare -A GOT_KEY=()
    for t in "${TODO[@]}"; do
      read -r repo tag apk url <<<"$t"
      k=$(key "$apk")
      [ -n "${GOT_KEY[$k]:-}" ] && { echo "$repo $tag" >> "$ANDROID_STATE"; continue; }
      if ! curl -fsSL --retry 3 -o "$TMP/$apk" "$url"; then
        problem "could not download $apk from $repo."
        continue
      fi
      res=$(timeout 300 adb -s "$SERIAL" install -r "$TMP/$apk" 2>&1 | tail -1)
      if [[ $res == Success* ]]; then
        GOT_KEY[$k]=1
        echo "$repo $tag" >> "$ANDROID_STATE"
        UPDATED+=("phone: $apk $tag")
        say "Phone: installed $apk $tag from $repo."
        # Keep copies where Josh keeps them.
        case $repo in
          carol-weeks/*) [ -d "$HOME/carol/android-apps" ] && cp "$TMP/$apk" "$HOME/carol/android-apps/" ;;
          *) cp "$TMP/$apk" "$HOME/Desktop/" 2>/dev/null ;;
        esac
      elif [[ $res == *INSTALL_FAILED_UPDATE_INCOMPATIBLE* || $res == *signatures* ]]; then
        # Signed with another key than the copy on the phone: never uninstall.
        echo "$repo $tag" >> "$ANDROID_STATE"
        NOTES+=("Phone: $apk from $repo is signed differently from the copy on the phone, so it was skipped.")
      elif [[ $res == *VERSION_DOWNGRADE* ]]; then
        echo "$repo $tag" >> "$ANDROID_STATE"
        NOTES+=("Phone: the phone already has a newer $apk than $repo $tag, so it was left alone.")
      else
        problem "phone did not install $apk from $repo: $res"
      fi
      rm -f "$TMP/$apk"
    done
    rm -rf "$TMP"
  fi
fi

rm -f "$STATE/known-repos.new" "$STATE/forks.check"

# ---------- the report ----------
SUMMARY=$STATE/last-run.txt
{
  echo "Daily Updater, $(date '+%A %B %-d, %Y at %-I:%M %p')."
  echo "This computer: $MACHINE."
  [ $CHECK = 1 ] && echo "Check only. Nothing was changed."
  if [ ${#UPDATED[@]} -gt 0 ]; then
    echo "Updated:"; printf -- '- %s\n' "${UPDATED[@]}"
  else
    echo "Nothing new was installed."
  fi
  [ ${#PROBLEMS[@]} -gt 0 ] && { echo "Problems:"; printf -- '- %s\n' "${PROBLEMS[@]}"; }
  [ ${#NOTES[@]} -gt 0 ] && { echo "Notes:"; printf -- '- %s\n' "${NOTES[@]}"; }
  echo "Full log: $LOG"
} > "$SUMMARY"
cat "$SUMMARY"
cat "$SUMMARY" >> "$LOG"

# The notification names what was updated (and any problems), so the person
# hears what changed without opening the report. Long lists are cut after 12.
notify_list() {
  local n=0 item out=""
  for item in "$@"; do
    n=$((n + 1))
    if [ $n -le 12 ]; then out+="$item"$'\n'; fi
  done
  [ $n -gt 12 ] && out+="and $((n - 12)) more."$'\n'
  printf '%s' "$out"
}
if [ ${#UPDATED[@]} -gt 0 ] || [ ${#PROBLEMS[@]} -gt 0 ]; then
  msg="${#UPDATED[@]} updated"
  [ ${#PROBLEMS[@]} -gt 0 ] && msg="$msg, ${#PROBLEMS[@]} problems"
  [ $PHONEONLY = 1 ] && msg="phone done, $msg"
  body=""
  [ ${#UPDATED[@]} -gt 0 ] && body+="Updated: "$'\n'"$(notify_list "${UPDATED[@]}")"$'\n'
  [ ${#PROBLEMS[@]} -gt 0 ] && body+="Problems: "$'\n'"$(notify_list "${PROBLEMS[@]}")"$'\n'
  body+="Details are in $SUMMARY"
  notify "Daily Updater: $msg" "$body"
elif [ $PHONEONLY = 1 ]; then
  if [ -n "$SERIAL" ] || [ ${#TODO[@]} = 0 ]; then
    notify "Daily Updater: your phone has every newest app"
  else
    notify "Daily Updater: could not reach the phone" "Check that USB debugging is allowed on the phone."
  fi
else
  notify "Daily Updater: no new updates" "Everything is already up to date. Next check at 8 AM, 12 PM or 8 PM."
fi
[ ${#PROBLEMS[@]} = 0 ]
