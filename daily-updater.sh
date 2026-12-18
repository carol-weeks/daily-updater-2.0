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
#
# It never removes a program, never touches a folder with unsaved changes or
# its own commits, and never runs a Sona system update (Sona does that itself).
set -uo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
CONF=${DAILY_UPDATER_CONF:-$HERE/programs.conf}
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/daily-updater
LOG=$STATE/log.txt
CHECK=0 ALL=0 PHONE=1
for a in "$@"; do
  case $a in
    --check) CHECK=1 ;;
    --all) ALL=1 ;;
    --no-phone) PHONE=0 ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done

mkdir -p "$STATE"
exec 9>"$STATE/lock"
if ! flock -n 9; then
  echo "Daily Updater is already running. Try again when it is finished."
  exit 0
fi

UPDATED=() PROBLEMS=() NOTES=()
say() { printf '%s\n' "$*"; printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }
problem() { say "Problem: $*"; PROBLEMS+=("$*"); }
NIX="nix --extra-experimental-features nix-command"

# ---------- read the settings ----------
COMPUTER=() OWNERS=() WATCH=() NEVER=() PHONE_USB="" PHONE_WIFI=""
while read -r kind rest; do
  case $kind in
    ''|'#'*) ;;
    computer) COMPUTER+=("$rest") ;;
    android-owners) read -ra OWNERS <<<"$rest" ;;
    watch-owners) read -ra WATCH <<<"$rest" ;;
    never) read -ra NEVER <<<"$rest" ;;
    phone-usb) PHONE_USB=$rest ;;
    phone-wifi) PHONE_WIFI=$rest ;;
  esac
done < "$CONF"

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
  name=${d#$HOME/}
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
  local d=$1 how=$2 arg=${3:-} name=${1#$HOME/} out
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
    result)
      if nix-build -Q "$d" -o "$d/result" >>"$LOG" 2>&1; then
        UPDATED+=("$name")
        say "$name built."
      else problem "$name did not build; the old version is still there."; fi ;;
  esac
}

CAROL_CHANGED=0 CAROL_SEEN=0
say "Checking your program folders for new code."
for line in "${COMPUTER[@]}"; do
  read -r path how arg <<<"$line"
  path=${path/#\~/$HOME}
  for d in $path; do
    [ -d "$d" ] || { [ "$d" = "$path" ] && NOTES+=("${d#$HOME/} is missing, skipped."); continue; }
    changed=0
    quiet=""; [ "$d" != "$path" ] && quiet=quiet
    pull "$d" $quiet && changed=1
    case $how in
      carol) CAROL_SEEN=1; [ $changed = 1 ] && CAROL_CHANGED=1 ;;
      pull-only) [ $changed = 1 ] && [ $CHECK = 0 ] && UPDATED+=("${d#$HOME/} (code only)") ;;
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

# ---------- step 2: brand-new repos ----------
gh_json() {
  # A public GitHub API call; uses the gh login when it works, else no login.
  gh api "$1" 2>/dev/null || curl -fsSL --retry 2 -H 'Accept: application/vnd.github+json' "https://api.github.com/$1" 2>/dev/null
}

say "Looking for brand-new repos."
KNOWN=$STATE/known-repos.txt
NOW=$STATE/known-repos.new
: > "$NOW"
for o in "${WATCH[@]}"; do
  page=1
  while :; do
    names=$(gh_json "users/$o/repos?per_page=100&page=$page" | python3 -c '
import json, sys
try: print("\n".join(r["full_name"] for r in json.load(sys.stdin)))
except Exception: pass')
    [ -z "$names" ] && break
    printf '%s\n' "$names" >> "$NOW"
    [ "$(printf '%s\n' "$names" | wc -l)" -lt 100 ] && break
    page=$((page + 1))
  done
done
sort -u -o "$NOW" "$NOW"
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
      gh_json "repos/$r/releases/latest" | python3 -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: sys.exit()
for a in d.get("assets", []):
    if a["name"].lower().endswith(".apk"):
        print(sys.argv[1], d["tag_name"], a["name"], a["browser_download_url"]); break' "$r" >> "$RELEASES"
    done
  done
  # Same app on two accounts: the same repo name.
  key() { basename "$1"; }
  TODO=()
  declare -A DONE_KEY=()
  while read -r repo tag apk url; do
    k=$(key "$repo")
    if grep -qx "$repo $tag" "$ANDROID_STATE"; then DONE_KEY[$k]=1; fi
  done < "$RELEASES"
  while read -r repo tag apk url; do
    k=$(key "$repo")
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
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/daily-updater.XXXXXX")
    declare -A GOT_KEY=()
    for t in "${TODO[@]}"; do
      read -r repo tag apk url <<<"$t"
      k=$(key "$repo")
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

if [ $CHECK = 0 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v notify-send >/dev/null; then
  if [ ${#UPDATED[@]} -gt 0 ] || [ ${#PROBLEMS[@]} -gt 0 ]; then
    msg="${#UPDATED[@]} updated"
    [ ${#PROBLEMS[@]} -gt 0 ] && msg="$msg, ${#PROBLEMS[@]} problems"
    notify-send -a "Daily Updater" "Daily Updater: $msg" "Details are in $SUMMARY" 2>/dev/null || true
  fi
fi
[ ${#PROBLEMS[@]} = 0 ]
