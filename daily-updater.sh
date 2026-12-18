#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Daily Updater: gets the newest versions of Josh's and Carol's programs from
# GitHub and installs them the way they are already installed on this computer,
# then puts new Android releases on the phone.
#
#   daily-updater.sh             normal run (the daily timer does this)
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

mkdir -p "$STATE"
exec 9>"$STATE/lock"
if [ $PHONEONLY = 1 ]; then
  # The phone was just plugged in: wait for a running update to finish first.
  flock -w 10800 9 || { echo "Daily Updater was busy for too long."; exit 0; }
elif ! flock -n 9; then
  echo "Daily Updater is already running. Try again when it is finished."
  exit 0
fi

UPDATED=() PROBLEMS=() NOTES=() TODO=()
say() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }
problem() { say "Problem: $*"; PROBLEMS+=("$*"); }
NIX="nix --extra-experimental-features nix-command"

# ---------- read the settings ----------
COMPUTER=() REPOS=() LOWNERS=() OWNERS=() WATCH=() NEVER=() PHONE_USB="" PHONE_WIFI=""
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

# A short name for a folder, for the report.
short() { case $1 in "$SRC"/*) basename "$1" ;; *) echo "${1#$HOME/}" ;; esac; }

is_never() {
  local x n
  x=$(basename "${1%.git}" | tr 'A-Z' 'a-z')
  for n in "${NEVER[@]}"; do [ "$x" = "$n" ] && return 0; done
  return 1
}

say "Daily Updater started$([ $CHECK = 1 ] && echo ', check only')."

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
  if ! git -C "$d" merge-base --is-ancestor "$here" "$there"; then
    NOTES+=("$name has its own commits that are not on GitHub, so it was left alone.")
    return 1
  fi
  if [ -n "$(git -C "$d" status --porcelain --untracked-files=no)" ]; then
    NOTES+=("$name has unsaved changes, so new code was not pulled in.")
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

install_one() {
  local d=$1 how=$2 arg=${3:-} name=$(short "$1") out
  [ $CHECK = 1 ] && { say "$name would be reinstalled ($how)."; return; }
  case $how in
    nix-profile)
      if out=$(nix-build -Q "$d" --no-out-link 2>>"$LOG") && profile_replace "$arg" "$out"; then
        UPDATED+=("$arg")
        say "$arg installed."
      else problem "$arg did not build or install; the old version is still there."; fi ;;
    script)
      if (cd "$d" && bash "$arg") >>"$LOG" 2>&1; then
        UPDATED+=("$name")
        say "$name installed with $arg."
      else problem "$name: its install script failed; see the log."; fi ;;
    nix-flake)
      if out=$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths "path:$d" 2>>"$LOG" | tail -1) \
         && [ -n "$out" ] && profile_replace "$arg" "$out"; then
        UPDATED+=("$arg")
        say "$arg installed."
      else problem "$arg did not build or install; the old version is still there."; fi ;;
    result)
      if nix-build -Q "$d" -o "$d/result" >>"$LOG" 2>&1; then
        UPDATED+=("$name")
        say "$name built."
      else problem "$name did not build; the old version is still there."; fi ;;
  esac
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
  # scripts/build-linux.sh builds with or without Nix.
  has scripts/build-linux.sh; case $? in 0) echo "script scripts/build-linux.sh"; return ;; 2) return ;; esac
  for f in install-local.sh sona/install-local.sh; do
    has "$f"; case $? in
      0) if command -v nix-build >/dev/null || ! needs_nix "$f"; then echo "script $f"; return; fi ;;
      2) return ;;
    esac
  done
  if command -v nix-build >/dev/null; then
    has default.nix; case $? in 0) echo "nix-profile $(basename "$full")"; return ;; 2) return ;; esac
  fi
  echo none
}

notify() {
  [ $CHECK = 0 ] && [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v notify-send >/dev/null \
    && notify-send -a "Daily Updater" "$1" "${2:-}" 2>/dev/null || true
}

CAROL_CHANGED=0 CAROL_SEEN=0
if [ $PHONEONLY = 0 ]; then
# Daily Updater keeps itself up to date too.
if [ -e "$HERE/.git" ] && pull "$HERE" quiet; then
  [ $CHECK = 0 ] && UPDATED+=("Daily Updater itself")
fi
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
  for o in "${LOWNERS[@]}"; do
    for full in $(own_repos "$o"); do
      name=$(basename "$full")
      is_never "$full" && continue
      [[ $seen == *" $name "* ]] && continue   # already handled (first account wins)
      seen="$seen$name "
      cached=$(grep -m1 "^$full " "$METHODS")
      read -r _ day how arg <<<"$cached"
      if [ -z "$cached" ] || { [ "$how" = none ] && [ $((today - day)) -ge 7 ]; }; then
        found=$(how_to_install "$full")
        read -r how arg <<<"${found:-error}"
        if [ "$how" = error ]; then problem "could not look at $full; it is checked again next time."; continue; fi
        grep -v "^$full " "$METHODS" > "$METHODS.tmp"; mv "$METHODS.tmp" "$METHODS"
        echo "$full $today $how $arg" >> "$METHODS"
      fi
      [ "$how" = none ] && continue
      REPOS+=("$full $how $arg")
    done
  done
fi

# "repo" lines: download the repo the first time, then treat it like a folder.
NEWCLONES=" "
for line in "${REPOS[@]}"; do
  read -r full how arg <<<"$line"
  is_never "$full" && continue
  d=$SRC/$(basename "$full")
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
for line in "${COMPUTER[@]}"; do
  read -r path how arg <<<"$line"
  path=${path/#\~/$HOME}
  for d in $path; do
    [ -d "$d" ] || { [ "$d" = "$path" ] && NOTES+=("$(short "$d") is missing, skipped."); continue; }
    changed=0
    quiet=""; [ "$d" != "$path" ] && quiet=quiet
    pull "$d" $quiet && changed=1
    [[ $NEWCLONES == *" $d "* ]] && changed=1
    case $how in
      carol) CAROL_SEEN=1; [ $changed = 1 ] && CAROL_CHANGED=1 ;;
      pull-only) [ $changed = 1 ] && [ $CHECK = 0 ] && UPDATED+=("$(short "$d") (code only)") ;;
      *) { [ $changed = 1 ] || [ $ALL = 1 ]; } && install_one "$d" "$how" "$arg" ;;
    esac
  done
done

if [ $CAROL_SEEN = 1 ] && { [ $CAROL_CHANGED = 1 ] || [ $ALL = 1 ]; }; then
  if [ $CHECK = 1 ]; then
    say "Carol's programs would be reinstalled."
  elif out=$(nix-build -Q --impure "$HOME/carol/carol-programs.nix" --no-out-link 2>>"$LOG") \
       && profile_replace carol-programs "$out"; then
    UPDATED+=("Carol's programs")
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
if [ -s "$NOW" ]; then
  [ $CHECK = 0 ] && awk '$2 == "fork" {print $1}' "$NOW" | sort -u > "$FORKS"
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
  problem "could not get the list of repos from GitHub."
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
if [ $PHONE = 1 ] && [ ${#OWNERS[@]} -gt 0 ]; then
  say "Looking for new Android releases."
  # One line per app: owner/repo tag apk-name url, newest release only.
  RELEASES=$STATE/android-releases.txt
  : > "$RELEASES"
  for o in "${OWNERS[@]}"; do
    for r in $(grep "^$o/" "$REPOLIST" 2>/dev/null); do
      is_never "$r" && continue
      grep -qx "$r" "$FORKS" 2>/dev/null && continue
      gh_json "repos/$r/releases/latest" | python3 -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: sys.exit()
for a in d.get("assets", []):
    if a["name"].lower().endswith(".apk"):
        print(sys.argv[1], d["tag_name"], a["name"], a["browser_download_url"]); break' "$r" >> "$RELEASES"
    done
  done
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

rm -f "$STATE/known-repos.new"

# ---------- the report ----------
SUMMARY=$STATE/last-run.txt
{
  echo "Daily Updater, $(date '+%A %B %-d, %Y at %-I:%M %p')."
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

if [ ${#UPDATED[@]} -gt 0 ] || [ ${#PROBLEMS[@]} -gt 0 ]; then
  msg="${#UPDATED[@]} updated"
  [ ${#PROBLEMS[@]} -gt 0 ] && msg="$msg, ${#PROBLEMS[@]} problems"
  [ $PHONEONLY = 1 ] && msg="phone done, $msg"
  notify "Daily Updater: $msg" "Details are in $SUMMARY"
elif [ $PHONEONLY = 1 ]; then
  if [ -n "$SERIAL" ] || [ ${#TODO[@]} = 0 ]; then
    notify "Daily Updater: your phone has every newest app"
  else
    notify "Daily Updater: could not reach the phone" "Check that USB debugging is allowed on the phone."
  fi
fi
[ ${#PROBLEMS[@]} = 0 ]
