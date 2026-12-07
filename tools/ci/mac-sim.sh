#!/usr/bin/env bash
# The Mac hand test, scripted: a person's first use of Redactor on a Mac (challenges A to N:
# first look in dark mode, paste and scrub, the hotkey, a password manager's copy, tricks to sneak
# a password past it, lock wipe, hide and come back, no helpers reading along, Settings, paste
# refused, someone else's socket, hidden characters, scrub from the keyboard), done as closely as
# a script can, on a GitHub macOS runner (real macOS on Apple hardware) or on a Mac.
#
#   tools/ci/mac-sim.sh <Redactor_<v>_universal.dmg> [--i-know-this-takes-my-desktop]
#
# It installs the app as a user does (attach the disk image, copy Redactor.app to /Applications,
# detach), opens it with `open` (Launch Services, as a double-click does), and goes through the
# challenges with posted keys and clicks (tools/ci/macos/keys.swift), the pasteboard (pbcopy,
# pbpaste, concealed.swift), the window list (windows.swift) and the accessibility tree, the one
# VoiceOver reads (ax.swift). One row per check: `<id> PASS|FAIL|SKIPPED <evidence>`, the id
# starting with the challenge's letter (0.x: getting the app and the probes; R: quit, relaunch
# and --scrub-clipboard; Z: clean-up). A step only a person can do (Gatekeeper's "Open Anyway", a
# real lock and unlock, a macOS privacy prompt, judging the look) is SKIPPED with the reason,
# never faked. Where posted keys do not arrive (probe 0.6), a check that needs them and fails is
# SKIPPED too, as in tools/ci/macos-smoke.sh.
#
# Made-up text only, with random parts, so a pasteboard left by an earlier run cannot pass a
# check. Screenshots only of Redactor's own windows (screencapture -l <window number>), never of
# the screen.
#
# It takes over the desktop: pasteboard, keyboard, mouse and dark mode (set back at the end),
# /Applications/Redactor.app and ~/Library/Application Support/Redactor (removed at the end). So
# it runs on a CI runner (CI=true), or on a Mac when told that this is fine and neither of those
# two exists yet: a person's own install and settings are never touched.
#
# Environment:
#   MAC_SIM_OUT=<dir>   shots/, logs/, results.md, results.tsv and tricks.md (default
#                       mac-sim-out, emptied first)
# The results table also goes to $GITHUB_STEP_SUMMARY. Exit 1 if any row is FAIL.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD

usage() {
  echo "usage: $0 <Redactor.dmg> [--i-know-this-takes-my-desktop]" >&2
  exit 64
}
dmg=
allowed=0
for arg in "$@"; do
  case "$arg" in
    --i-know-this-takes-my-desktop) allowed=1 ;;
    -*) usage ;;
    *)
      [ -z "$dmg" ] || usage
      dmg=$arg
      ;;
  esac
done
[ -n "$dmg" ] || usage
if [ "$(uname -s)" != Darwin ]; then
  echo "mac-sim: this needs macOS" >&2
  exit 2
fi
if [ "${CI:-}" != true ] && [ "$allowed" -ne 1 ]; then
  echo "mac-sim: this takes over the pasteboard, keyboard, mouse and dark mode, and installs" >&2
  echo "Redactor into /Applications. On a Mac without Redactor run:" >&2
  echo "  $0 $dmg --i-know-this-takes-my-desktop" >&2
  exit 2
fi
for tool in swiftc hdiutil ditto pbcopy pbpaste screencapture open pgrep perl xattr spctl \
  osascript defaults sw_vers /usr/libexec/PlistBuddy; do
  if ! command -v "$tool" >/dev/null; then
    echo "mac-sim: $tool is missing" >&2
    exit 2
  fi
done
[ -f "$dmg" ] || {
  echo "mac-sim: no such file: $dmg" >&2
  exit 2
}
dmg="$(cd "$(dirname "$dmg")" && pwd)/$(basename "$dmg")"

app=/Applications/Redactor.app
exe=$app/Contents/MacOS/Redactor
# Where macOS runs a quarantined app from (App Translocation), for the quarantine check (0.5).
translocated='/AppTranslocation/.*/Redactor\.app/Contents/MacOS/Redactor'
data="$HOME/Library/Application Support/Redactor"
if [ "${CI:-}" != true ] && { [ -e "$app" ] || [ -e "$data" ]; }; then
  echo "mac-sim: $app or ~/Library/Application Support/Redactor exists. This run installs and" >&2
  echo "removes both: quit Redactor and move yours to another folder first." >&2
  exit 2
fi
# pbcopy and pbpaste take their text encoding from the locale.
export LC_ALL=en_US.UTF-8

out=${MAC_SIM_OUT:-mac-sim-out}
rm -rf "$out"
mkdir -p "$out/shots" "$out/logs"
out=$(cd "$out" && pwd)
tmp=${TMPDIR:-/tmp}
work=$(mktemp -d "${tmp%/}/mac-sim.XXXXXX")

# What the clean-up undoes. An empty array under set -u needs the +-form: a Mac's own /bin/bash
# is 3.2.
pids=()
mounted=
installed=0
socket_made=
dark_set=0
app_pid=
bundle_id=unknown
version=unknown

log() { echo "mac-sim: $*"; }
yn() { if [ -n "$1" ]; then echo yes; else echo no; fi; }

# set_dark true|false: the system's dark mode, as System Settings > Appearance sets it (through
# System Events), else as a default that apps read when they start.
dark_how=
set_dark() {
  if perl -e 'alarm shift; exec @ARGV' 20 osascript -e \
    "tell application \"System Events\" to tell appearance preferences to set dark mode to $1" \
    >>"$work/osascript.log" 2>&1; then
    dark_how="System Events"
  else
    if [ "$1" = true ]; then
      defaults write -g AppleInterfaceStyle Dark
    else
      defaults delete -g AppleInterfaceStyle 2>/dev/null || true
    fi
    dark_how="defaults write -g AppleInterfaceStyle (System Events refused, see logs/osascript.log)"
  fi
}

# shellcheck disable=SC2329 # the EXIT trap
cleanup() {
  local p=""
  for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null || true; done
  if [ -n "$mounted" ]; then hdiutil detach -force -quiet "$mounted" 2>/dev/null || true; fi
  pkill -f -- "$exe" 2>/dev/null || true
  pkill -f -- '/quarantined/Redactor\.app/Contents/MacOS/Redactor' 2>/dev/null || true
  if [ -n "$socket_made" ]; then sudo -n rm -f "$socket_made" 2>/dev/null || true; fi
  if [ "$dark_set" -eq 1 ]; then set_dark false || true; fi
  if [ "$installed" -eq 1 ]; then rm -rf "$app" "$data"; fi
  wait 2>/dev/null || true
  cp "$work"/*.log "$out/logs/" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# wait_for <seconds> <command...>: poll every 100 ms until the command succeeds.
wait_for() {
  local tries=$(($1 * 10))
  shift
  while [ "$tries" -gt 0 ]; do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 0.1
    tries=$((tries - 1))
  done
  return 1
}

# gone <pid>: the process has exited (a zombie that its parent has not reaped counts).
gone() {
  local stat=""
  stat=$(ps -o stat= -p "$1" 2>/dev/null) || return 0
  [[ $stat == Z* ]]
}

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }

# ---------------------------------------------------------------------------------------------
# The helpers, built once (tools/ci/macos/*.swift).
bin="$work/bin"
mkdir -p "$bin"
for helper in keys windows notify concealed hotkey ax pixels; do
  if ! swiftc -O -o "$bin/$helper" "$root/tools/ci/macos/$helper.swift" >"$work/swiftc-$helper.log" 2>&1; then
    echo "mac-sim: the helper $helper.swift did not build" >&2
    tail -n 20 "$work/swiftc-$helper.log" >&2
    exit 1
  fi
done
key() { "$bin/keys" key "$@" >>"$work/keys.log" 2>&1; }
typed() { "$bin/keys" type "$1" >>"$work/keys.log" 2>&1; }

# ---------------------------------------------------------------------------------------------
# The made-up text of this run.
n=$(od -An -N2 -tu2 /dev/urandom | tr -d ' \n')
n4=$((n % 9000 + 1000))
n2=$((n % 90 + 10))
pw1="Maple-River-Lantern-$n4"
pw2="Cobalt-tree$n2"
email="test.user$n4@example.com"
# 555-0100 to 555-0199: set aside for made-up numbers.
phone="+1 202 555 01$n2"
test_lines="db_password = \"$pw1\"
login: $email, phone $phone
password: $pw2"
pm_line="password: Fake-Test-$n4"
sentinel="mac-sim sentinel $$"
secrets=("$pw1" "$pw2" "Fake-Test-$n4")

# ---------------------------------------------------------------------------------------------
# Results: one row per check.
rows=()
passed=0
failed=0
skipped=0
# row <id> <PASS|FAIL|SKIPPED> <evidence>. The evidence never carries a test password.
row() {
  local ev=$3 s="" mask='<test password>'
  for s in "${secrets[@]}"; do ev=${ev//"$s"/$mask}; done
  ev=$(printf '%s' "$ev" | tr '\t\n' '  ')
  rows+=("$1"$'\t'"$2"$'\t'"$ev")
  echo "MAC-SIM $1 $2 $ev"
  case "$2" in
    PASS) passed=$((passed + 1)) ;;
    SKIPPED) skipped=$((skipped + 1)) ;;
    *) failed=$((failed + 1)) ;;
  esac
}
keys_arrive=0
# keyed <id> <1|0> <evidence>: a check that needs posted keys. Where the key probe (0.6) showed
# that they do not arrive on this machine, its failure is SKIPPED, not FAIL.
keyed() {
  if [ "$2" -eq 1 ]; then
    row "$1" PASS "$3"
  elif [ "$keys_arrive" -eq 0 ]; then
    row "$1" SKIPPED "posted keys do not arrive on this machine (0.6); it failed: $3"
  else
    row "$1" FAIL "$3"
  fi
}

finish() {
  local tsv=$out/results.tsv md=$out/results.md id="" st="" ev="" summary=""
  printf '%s\n' ${rows[@]+"${rows[@]}"} | LC_ALL=C sort -s -t $'\t' -k1,1 >"$tsv"
  {
    echo "| Check | Result | Evidence |"
    echo "|---|---|---|"
    while IFS=$'\t' read -r id st ev; do
      printf '| %s | %s | %s |\n' "$id" "$st" "$(printf '%s' "$ev" | sed 's/|/\\|/g')"
    done <"$tsv"
  } >"$md"
  summary="mac-sim: $passed passed, $failed failed, $skipped skipped on macOS $(sw_vers -productVersion) $(uname -m), Redactor $version"
  echo "$summary"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### The Mac hand test, scripted (macOS $(sw_vers -productVersion), $(uname -m))"
      echo
      cat "$md"
      echo
      echo "$summary"
      echo
      echo "SKIPPED: a step only a person can do, or a limit of this machine; the reason is in the row."
      echo "Shots of Redactor's own window, the tricks of E1 and the logs: this job's artifact."
    } >>"$GITHUB_STEP_SUMMARY"
  fi
  if [ "$failed" -eq 0 ] && [ "${#rows[@]}" -gt 0 ]; then exit 0; fi
  exit 1
}

# Each challenge runs as `challenge_x || ended x $?`: a command that fails inside it does not end
# the run (errexit is off in a function called that way); each check decides from what it sees.
ended() { log "challenge $1 ended early (exit $2)"; }

# ---------------------------------------------------------------------------------------------
# The pasteboard. `count` is its change count: it rises with every copy, by anyone.
clip_get() { pbpaste 2>/dev/null; }
clip_is() { [ "$(clip_get)" = "$1" ]; }
clip_set() {
  printf '%s' "$1" | pbcopy
  clip_is "$1"
}
count() { "$bin/concealed" count; }
# shellcheck disable=SC2329 # run through wait_for
count_rose() { [ "$(count)" -gt "$1" ]; }
has_password() {
  local c=""
  c=$(clip_get) || return 1
  [[ $c == *"$pw1"* || $c == *"$pw2"* ]]
}
# shellcheck disable=SC2329 # run through wait_for
lines_scrubbed() {
  local c=""
  c=$(clip_get) && [[ $c == *"[REDACTED"* ]] && ! has_password
}
# shellcheck disable=SC2329 # run through wait_for
pii_scrubbed() {
  local c=""
  lines_scrubbed && c=$(clip_get) && [[ $c != *"$email"* && $c != *"$phone"* ]]
}
what_is_there() { # a short description of the pasteboard for a FAIL row, never a password
  local c=""
  c=$(clip_get || true)
  if has_password; then echo "the pasteboard still holds a test password"; else echo "the pasteboard holds ${#c} characters"; fi
}
# gets_through <needle> < text: the needle is in the text, spaces and invisible characters left
# out on both sides (a password with odd spaces or a zero-width space in it still reads as one).
gets_through() {
  perl -CSDA -e 'my $n = shift; local $/; my $t = <STDIN> // "";
    for ($n, $t) { s/[\s\x{00AD}\x{200B}-\x{200F}\x{202A}-\x{202E}\x{2060}-\x{2064}\x{FEFF}]//g }
    exit(index($t, $n) >= 0 ? 0 : 1)' "$1"
}

# ---------------------------------------------------------------------------------------------
# The app and its windows.
# Windows of <pid> at <layer> (default 0, ordinary windows), as windows.swift lists them.
windows_of() { "$bin/windows" list 2>>"$work/windows.log" | awk -F'\t' -v pid="$1" -v layer="${2:-0}" '$5 == pid && $2 == layer'; }
shown() { [ -n "$app_pid" ] && windows_of "$app_pid" | awk -F'\t' '$4 == "true" { split($3, s, "x"); if (s[1] >= 200 && s[2] >= 200) found = 1 } END { exit !found }'; }
# shellcheck disable=SC2329 # run through wait_for
shown_full() { [ -n "$app_pid" ] && windows_of "$app_pid" | awk -F'\t' '$4 == "true" { split($3, s, "x"); if (s[1] >= 960 && s[2] >= 640) found = 1 } END { exit !found }'; }
# shellcheck disable=SC2329 # run through wait_for
not_shown() { ! shown; }
running() { [ -n "$app_pid" ] && ! gone "$app_pid"; }
instances() { pgrep -f -- "$exe" | grep -c . || true; }
front() { [ -n "$app_pid" ] && "$bin/windows" activate "$app_pid" >>"$work/windows.log" 2>&1; }
is_front() { [ -n "$app_pid" ] && [ "$("$bin/windows" frontmost 2>/dev/null)" = "$app_pid" ]; }
win_id() { [ -n "$app_pid" ] && "$bin/windows" id "$app_pid" "${1:-0}" 2>>"$work/windows.log"; }
# Redactor's icon in the menu bar, one line per icon: `<how> <x,y> <w>x<h>`. Asked of the app
# through accessibility when allowed (how = ax): macOS 26 hands the window that draws the icon to
# Control Center, so the window list no longer shows it as Redactor's. Else its own windows in the
# top 50 pt above the ordinary layer (how = layer<n>), as macOS 15 and earlier list them.
menu_bar_items() {
  [ -n "$app_pid" ] || return 0
  local found=""
  if [ "$ax_ok" -eq 1 ]; then
    found=$(ax extras "$app_pid" | awk -F'\t' '{ split($1, p, ","); split($2, s, "x"); if (p[2] < 50 && s[1] > 0) print "ax", $1, $2 }' || true)
  fi
  if [ -z "$found" ]; then
    found=$("$bin/windows" list 2>>"$work/windows.log" |
      awk -F'\t' -v pid="$app_pid" '$5 == pid && $2 != 0 && $4 == "true" { split($6, p, ","); if (p[2] < 50) print "layer" $2, $6, $3 }' || true)
  fi
  [ -z "$found" ] || printf '%s\n' "$found"
}
# Its other windows above the ordinary ones (a context menu is one), for a before/after compare.
popups() {
  [ -n "$app_pid" ] || return 0
  "$bin/windows" list 2>>"$work/windows.log" |
    awk -F'\t' -v pid="$app_pid" '$5 == pid && $2 != 0 && $4 == "true" { split($6, p, ","); if (p[2] >= 50) print $2, $3, $6 }' | sort
}
# The owners of the windows on screen (names only), to see a macOS prompt come up.
owners() { "$bin/windows" list 2>>"$work/windows.log" | awk -F'\t' '$4 == "true" { print $1 }' | sort -u; }
new_owners() { # new_owners <before>: owners on screen now that were not before (not Redactor, Finder)
  local new=""
  new=$(owners | comm -13 <(printf '%s\n' "$1") - | grep -vx -e Redactor -e Finder | tr '\n' ' ' | sed 's/ $//' || true)
  echo "${new:-none}"
}
# look <png>: light, dark, mid or blank, from the picture's mean brightness (pixels.swift).
look() {
  local m="" luma=""
  m=$("$bin/pixels" mean "$1" 2>>"$work/pixels.log" || true)
  luma=${m##* }
  case "$luma" in
    '' | *[!0-9]*) echo blank ;;
    *)
      if [ "$luma" -ge 160 ]; then echo light; elif [ "$luma" -le 100 ]; then echo dark; else echo mid; fi
      ;;
  esac
}
luma_of() { "$bin/pixels" mean "$1" 2>>"$work/pixels.log" | awk 'NF == 4 { print $4 }' || true; }
# point <fx> <fy>: a point at those fractions of Redactor's largest window, in screen points.
point() {
  windows_of "$app_pid" | awk -F'\t' -v fx="$1" -v fy="$2" '$4 == "true" { split($3, s, "x"); a = s[1] * s[2]; if (a > best) { best = a; split($6, p, ","); x = p[1] + int(s[1] * fx); y = p[2] + int(s[2] * fy) } } END { if (best) print x, y }'
}
# A click in the left pane's text, above its empty-state picture.
click_input() {
  local pt="" x="" y=""
  pt=$(point 0.18 0.2)
  [ -n "$pt" ] || return 1
  read -r x y <<<"$pt"
  "$bin/keys" leftclick "$x" "$y" >>"$work/keys.log" 2>&1
}
first_run_saved() { grep -q '"firstRunDone": *true' "$data/settings.json" 2>/dev/null; }

# shot <name> [layer]: a picture of Redactor's own window (never of the screen).
shot() {
  local id=""
  if ! id=$(win_id "${2:-0}"); then
    log "no window of Redactor on screen for the shot $1"
    return 0
  fi
  screencapture -x -o -l"$id" "$out/shots/$1.png" 2>>"$work/screencapture.log" ||
    log "no shot $1 (see logs/screencapture.log)"
}

# menu_bar_shot <name>: a picture of Redactor's menu bar icon only (the first of menu_bar_items):
# its own window when listed, else just the icon's rectangle of the screen.
menu_bar_shot() {
  local first="" how="" at="" size=""
  first=$(menu_bar_items | head -n 1)
  [ -n "$first" ] || return 0
  read -r how at size <<<"$first"
  if [ "$how" = ax ]; then
    screencapture -x -R"$at,${size/x/,}" "$out/shots/$1.png" 2>>"$work/screencapture.log" ||
      log "no shot $1 (see logs/screencapture.log)"
  else
    shot "$1" "${how#layer}"
  fi
}

# launch [args...]: open the installed app as a double-click does (with arguments through
# `open --args`); its pid goes to $app_pid. Fails when no process shows within 30 s.
launch() {
  if [ "$#" -gt 0 ]; then
    open "$app" --args "$@" >>"$work/open.log" 2>&1 || return 1
  else
    open "$app" >>"$work/open.log" 2>&1 || return 1
  fi
  app_pid=
  local tries=300
  while [ "$tries" -gt 0 ]; do
    app_pid=$(pgrep -o -f -- "$exe" 2>/dev/null || true)
    [ -n "$app_pid" ] && return 0
    sleep 0.1
    tries=$((tries - 1))
  done
  return 1
}

# ready: Redactor runs with its window on screen and in front (started or shown if need be).
ready() {
  if ! running; then
    launch || return 1
    wait_for 30 shown_full || return 1
    # The page loads its settings and app_info after the window shows.
    sleep 3
  elif ! shown; then
    open "$app" >>"$work/open.log" 2>&1 || true
    wait_for 10 shown || return 1
  fi
  front || true
}

# quit_app: Cmd+Q as a person quits, with Redactor in front only (the keys would quit another
# app); SIGTERM when that does not end it. How it ended goes to $quit_how.
quit_how=
quit_app() {
  quit_how="not running"
  running || {
    app_pid=
    return 0
  }
  front || true
  if is_front; then key q cmd || true; fi
  if wait_for 5 gone "$app_pid"; then
    quit_how="Cmd+Q"
  else
    kill "$app_pid" 2>/dev/null || true
    if wait_for 5 gone "$app_pid"; then quit_how="SIGTERM (Cmd+Q did not end it)"; else
      kill -9 "$app_pid" 2>/dev/null || true
      quit_how="SIGKILL"
    fi
  fi
  app_pid=
}

# palette <words>: Cmd+K, type the words, Return: runs the first command the palette shows.
palette() {
  key k cmd || true
  sleep 0.8
  typed "$1" || true
  sleep 0.4
  key return || true
  sleep 1.5
}

# The accessibility tree (ax.swift); ax_ok once this process may read it (0.7).
ax_ok=0
ax() { "$bin/ax" "$@" 2>>"$work/ax.log"; }
ax_text() { "$bin/ax" text "$app_pid" 2>>"$work/ax.log" || true; }
ax_has() {
  local t=""
  t=$(ax_text)
  [[ $t == *"$1"* ]]
}
ax_lacks() { ! ax_has "$1"; }
# notices: how many 'Clipboard scrubbed' notices the window text on stdin holds (a title per notice).
notices() { grep -c $'^AXStaticText\tClipboard scrubbed$' || true; }
# ax_seen <seconds> <text>: the window shows the text within that time (a notice leaves after
# 3.6 s); everything it showed then is in $seen.
seen=
ax_seen() {
  local tries=$(($1 * 4))
  seen=
  while [ "$tries" -gt 0 ]; do
    seen=$(ax_text)
    [[ $seen == *"$2"* ]] && return 0
    sleep 0.25
    tries=$((tries - 1))
  done
  return 1
}
# keep <name> <text>: what the tree showed, for the logs (made-up text only).
keep() { printf '%s\n' "$2" >"$out/logs/ax-$1.txt"; }

# first_frames <prefix> <bad: light|dark>: pictures of the window from the moment it is on
# screen, as fast as screencapture goes, for 2 s; the first and the last go to shots/. Sets
# fr_list (`ms:look` per picture), fr_n, fr_bad (ms of the first and last picture with the bad
# look, empty if none) and fr_wait (ms from the call to the window).
fr_list=
fr_n=0
fr_bad=
fr_wait=
first_frames() {
  local start="" t0="" t="" id="" f="" seen_look="" first="" last="" dir="$work/frames-$1"
  fr_list="" fr_n=0 fr_bad="" fr_wait=""
  start=$(now_ms)
  wait_for 30 win_id || return 1
  id=$(win_id) || return 1
  t0=$(now_ms)
  fr_wait=$((t0 - start))
  mkdir -p "$dir"
  while :; do
    t=$(($(now_ms) - t0))
    [ "$t" -le 2000 ] || break
    f="$dir/$fr_n.png"
    screencapture -x -o -l"$id" "$f" 2>>"$work/screencapture.log" || true
    seen_look=$(look "$f")
    fr_list="$fr_list $t:$seen_look"
    if [ "$seen_look" = "$2" ]; then
      first=${first:-$t}
      last=$t
    fi
    fr_n=$((fr_n + 1))
  done
  [ -n "$first" ] && fr_bad="$first $last"
  [ -f "$dir/0.png" ] && cp "$dir/0.png" "$out/shots/$1-first-picture.png"
  [ "$fr_n" -gt 1 ] && [ -f "$dir/$((fr_n - 1)).png" ] && cp "$dir/$((fr_n - 1)).png" "$out/shots/$1-at-2s.png"
  return 0
}

# What macOS and WebKit may keep for the app in ~/Library, beyond its settings folder.
library_items() {
  printf '%s\n' "$HOME/Library/Caches/$bundle_id" "$HOME/Library/WebKit/$bundle_id" \
    "$HOME/Library/HTTPStorages/$bundle_id" "$HOME/Library/HTTPStorages/$bundle_id.binarycookies" \
    "$HOME/Library/Cookies/$bundle_id.binarycookies" "$HOME/Library/Preferences/$bundle_id.plist" \
    "$HOME/Library/Saved Application State/$bundle_id.savedState"
}
tilde() { sed "s|^$HOME|~|; s|$bundle_id|<app id>|g"; }

# =============================================================================================
# 0. Get the app: install from the disk image as a user does.
mkdir "$work/mnt"
if ! hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$work/mnt" "$dmg" >>"$work/hdiutil.log" 2>&1; then
  row 0.1 FAIL "hdiutil attach failed: $(tail -n 1 "$work/hdiutil.log")"
  finish
fi
mounted=$work/mnt
if [ ! -d "$mounted/Redactor.app" ]; then
  row 0.1 FAIL "the image holds no Redactor.app, only: $(find "$mounted" -mindepth 1 -maxdepth 1 -exec basename {} \; | tr '\n' ' ')"
  finish
fi
plist=$mounted/Redactor.app/Contents/Info.plist
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || echo unknown)
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || echo unknown)
# What of the app lies in ~/Library before the run: left alone at the end.
existed_before=$(library_items | while IFS= read -r p; do if [ -e "$p" ]; then echo "$p"; fi; done)
drag_target=no
if [ -L "$mounted/Applications" ] && [ "$(readlink "$mounted/Applications")" = /Applications ]; then drag_target=yes; fi
rm -rf "$app"
if ! ditto "$mounted/Redactor.app" "$app" 2>>"$work/ditto.log"; then
  row 0.1 FAIL "ditto could not copy Redactor.app to /Applications: $(tail -n 1 "$work/ditto.log")"
  finish
fi
installed=1
hdiutil detach -quiet "$mounted" 2>>"$work/hdiutil.log" || hdiutil detach -force -quiet "$mounted" 2>>"$work/hdiutil.log" || true
mounted=
if [ "$drag_target" = yes ] && [ -x "$exe" ]; then
  row 0.1 PASS "the image holds Redactor.app and a link to /Applications to drag it onto; copied to /Applications with ditto (as a Finder drag copies), image detached"
else
  row 0.1 FAIL "link to /Applications in the image: $drag_target; executable after the copy: $([ -x "$exe" ] && echo yes || echo no)"
fi

# 0.2 The quarantine flag a browser download sets (gh and a local build set none).
q_dmg=$(xattr -p com.apple.quarantine "$dmg" 2>/dev/null || true)
q_app=$(xattr -p com.apple.quarantine "$app" 2>/dev/null || true)
if [ -n "$q_app" ]; then
  log "the installed app carries a quarantine flag: clearing it with xattr -dr (a person clicks Open Anyway instead, 0.3)"
  xattr -dr com.apple.quarantine "$app"
  row 0.2 PASS "the installed app carried a quarantine flag: cleared with xattr -dr com.apple.quarantine (said in the log); a person clicks Open Anyway instead"
elif [ -n "$q_dmg" ]; then
  log "the disk image carries a quarantine flag, the copied app none: nothing to clear"
  row 0.2 PASS "the disk image carries a quarantine flag, the copied app none: nothing cleared"
else
  log "no quarantine flag on the disk image or the app: nothing to clear"
  row 0.2 PASS "no quarantine flag on the disk image or the app (not downloaded by a browser): nothing cleared"
fi

# 0.3 Gatekeeper: what it says about the app. "Open Anyway" is a person's step.
gk_status=$(spctl --status 2>&1 || true)
gk_status=${gk_status%%$'\n'*}
gk_says=$(spctl --assess --type execute -v "$app" 2>&1 || true)
gk_says=$(printf '%s' "$gk_says" | sed "s|$app|Redactor.app|g" | tr '\n' ' ' | sed 's/ *$//')
row 0.3 SKIPPED "Open Anyway needs a person (System Settings > Privacy & Security, then the password or Touch ID). Gatekeeper here: $gk_says ($gk_status); whether it blocks a quarantined copy: 0.5"

# 0.4 The installed app starts as a program and knows its version.
got=$(perl -e 'alarm shift; exec @ARGV' 10 "$exe" --version 2>>"$work/version.log" || true)
archs=$(lipo -archs "$exe" 2>/dev/null || echo unknown)
if [ "$got" = "Redactor $version" ]; then
  row 0.4 PASS "Redactor --version printed 'Redactor $version' (binary: $archs; this Mac: $(uname -m))"
else
  row 0.4 FAIL "Redactor --version printed '$got', expected 'Redactor $version' (binary: $archs; this Mac: $(uname -m))"
fi

# 0.6 Posted keys reach a Carbon hotkey (the API of Redactor's hotkey), as macos-smoke.sh's K0.
"$bin/hotkey" 10 >"$work/hotkey.out" 2>&1 &
probe=$!
pids+=("$probe")
# shellcheck disable=SC2329 # run through wait_for
probe_said() { grep -q "^$1" "$work/hotkey.out"; }
if ! wait_for 5 probe_said ready; then
  row 0.6 SKIPPED "the key probe could not hold Control+Option+J: $(head -c 120 "$work/hotkey.out" | tr '\n' ' ')"
else
  key j ctrl alt || true
  if wait_for 5 probe_said fired; then
    keys_arrive=1
    row 0.6 PASS "a posted Control+Option+J fired a Carbon hotkey within 5 s: posted keys arrive here"
  else
    row 0.6 SKIPPED "a posted Control+Option+J did not fire a Carbon hotkey within 5 s: rows that need posted keys say SKIPPED when they fail"
  fi
fi
kill "$probe" 2>/dev/null || true

# 0.7 This process may read the accessibility tree (the window's texts, Settings, the menus).
if ax trusted >/dev/null; then
  ax_ok=1
  row 0.7 PASS "this process may use the accessibility API: notices, Settings, menus and the focus are read from the tree VoiceOver reads"
else
  row 0.7 SKIPPED "accessibility is not granted to this process (a person allows it in System Settings > Privacy & Security > Accessibility): rows that read the window go by the shots"
fi

# Dark mode on before the first start, as challenge A asks.
dark_before=$(defaults read -g AppleInterfaceStyle 2>/dev/null || echo Light)
dark_on=0
if [ "$dark_before" = Dark ]; then
  dark_on=1
  dark_how="already on"
else
  set_dark true || true
  dark_set=1
  if [ "$(defaults read -g AppleInterfaceStyle 2>/dev/null || true)" = Dark ]; then dark_on=1; fi
fi
log "dark mode: $([ "$dark_on" -eq 1 ] && echo on || echo off) ($dark_how)"

# =============================================================================================
# A. First look: dark mode, the first frames, the title bar buttons, the menu bar icon.
challenge_a() {
  local from="" to="" b="" cy="" missing="" centres="" items="" how="" at="" size="" extras="" first_look=""
  if ! launch; then
    row A1 FAIL "open did not start Redactor within 30 s (see logs/open.log)"
    return 1
  fi
  if ! first_frames A1 light; then
    row A1 FAIL "Redactor runs (pid $app_pid) but no window of it came on screen within 30 s"
    return 1
  fi
  if [ "$dark_on" -ne 1 ]; then
    row A1 SKIPPED "dark mode could not be turned on ($dark_how), so a white flash cannot be told from the light look; pictures (ms:look):$fr_list"
  elif [ -n "$fr_bad" ]; then
    read -r from to <<<"$fr_bad"
    row A1 FAIL "dark mode on ($dark_how): light pictures of the window from $from to $to ms after it showed, about $((to - from + 2000 / fr_n)) ms of white (the hand test calls a flash a known limit; first_frame.rs means the first frame to be dark); $fr_n pictures (ms:look):$fr_list"
  else
    row A1 PASS "dark mode on ($dark_how): window on screen $fr_wait ms after open; $fr_n pictures in its first 2 s, none light (ms:look):$fr_list"
  fi
  wait_for 30 shown_full || true
  # A5 the first look is a Mac's (F19): read as soon as the window is full size, perhaps before
  # app_info has answered: no Windows caption buttons in the page and no 'Ctrl' keycaps.
  if [ "$ax_ok" -eq 1 ]; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      first_look=$(ax_text)
      [ -n "$first_look" ] && break
      sleep 0.1
    done
    if [ -z "$first_look" ]; then
      row A5 SKIPPED "the window's accessibility tree was still empty 1 s after it showed: look at A-window.png"
    elif grep -q -E $'^AXButton\t(Minimize|Maximize)$' <<<"$first_look" || grep -q -w Ctrl <<<"$first_look"; then
      row A5 FAIL "the first look is Windows' (F19): $(grep -E $'^AXButton\t(Minimize|Maximize)$|Ctrl' <<<"$first_look" | head -n 3 | tr '\t\n' ' ;')"
    else
      row A5 PASS "the first look is a Mac's: no Minimize or Maximize button in the page and no 'Ctrl' in its texts, read as soon as the window was full size"
    fi
  else
    row A5 SKIPPED "no accessibility here to read the first look: look at A-window.png"
  fi
  sleep 3
  shot A-window
  # Access may be granted while the web view still answers nothing: then the shots decide.
  if [ "$ax_ok" -eq 1 ] && [ -z "$(ax_text)" ]; then
    ax_ok=0
    log "the window's accessibility tree is empty although access is granted: rows that read the window go by the shots"
  fi

  # A2 the red, yellow and green buttons, against Redactor's 44-pt title bar (--titlebar-h in
  # app/ui/src/styles/tokens.css): their centre should sit near its middle, 22 pt down.
  if [ "$ax_ok" -ne 1 ]; then
    row A2 SKIPPED "no accessibility here to find the buttons: look at A-window.png"
  elif ! b=$(ax buttons "$app_pid") || [ -z "$b" ]; then
    row A2 FAIL "accessibility found no window buttons (see logs/ax.log); look at A-window.png"
  else
    missing=$(printf '%s\n' "$b" | awk -F'\t' '$2 == "missing" { printf "%s ", $1 }')
    centres=$(printf '%s\n' "$b" | awk -F'\t' '$2 != "missing" { split($2, p, ","); split($3, s, "x"); printf "%s at %d,%d; ", $1, p[1] + s[1] / 2, p[2] + s[2] / 2 }')
    cy=$(printf '%s\n' "$b" | awk -F'\t' '$1 == "close" && $2 != "missing" { split($2, p, ","); split($3, s, "x"); print int(p[2] + s[2] / 2) }')
    if [ -n "$missing" ] || [ -z "$cy" ]; then
      row A2 FAIL "window buttons missing: ${missing:-close}; found: $centres"
    elif [ "$cy" -ge 18 ] && [ "$cy" -le 26 ]; then
      row A2 PASS "the three buttons are there, centres in pt from the window's top left: ${centres%; }; the middle of Redactor's 44-pt title bar is 22 pt down: they sit in it. The look: A-window.png"
    else
      row A2 FAIL "the buttons' centre is $cy pt down, the middle of Redactor's 44-pt title bar 22 pt ($((cy - 22)) pt off; traffic_light_position in webview.rs moves them); centres: ${centres%; }. The look: A-window.png"
    fi
  fi

  # A3 the menu bar icon: Redactor's status item, asked of the app or found in the window list.
  items=$(menu_bar_items)
  if [ -n "$items" ]; then
    read -r how at size <<<"$(printf '%s\n' "$items" | head -n 1)"
    menu_bar_shot A3-menu-bar-icon
    row A3 PASS "Redactor has an icon in the menu bar ($size pt at $at, found $([ "$how" = ax ] && echo 'through accessibility' || echo "as its own window, ${how/layer/layer }")); see A3-menu-bar-icon.png"
  else
    extras=$([ "$ax_ok" -eq 1 ] && ax extras "$app_pid" | tr '\t\n' ' ;' || true)
    row A3 FAIL "no icon of Redactor in the menu bar: accessibility extras: ${extras:-none}; no window of its own in the top 50 pt above the ordinary layer"
  fi
}

# I1. The welcome card of the first start names the hotkey as Control, Option and R.
challenge_i1() {
  local t=""
  if ! running; then
    row I1 FAIL "Redactor is not running after its first start (A1)"
    return 1
  fi
  shot I1-welcome-card
  if [ "$ax_ok" -ne 1 ]; then
    row I1 SKIPPED "no accessibility here to read the card: look at I1-welcome-card.png"
  else
    t=$(ax_text)
    keep I1 "$t"
    if [[ $t != *"Get started"* ]]; then
      row I1 FAIL "no welcome card on the first start (no 'Get started' in the window); see I1-welcome-card.png"
    elif [[ ($t == *"Control+Option+R"* || ($t == *$'\t'Control* && $t == *$'\t'Option*)) && $t != *Ctrl* && $t != *"Alt+"* ]]; then
      row I1 PASS "the welcome card (first start) shows the hotkey as keycaps Control, Option, R; no 'Ctrl' or 'Alt+' anywhere in the window"
    else
      row I1 FAIL "the welcome card does not name the hotkey Control, Option, R (see logs/ax-I1.txt and I1-welcome-card.png)"
    fi
  fi
  # Close the card as a person does (an open card holds the keys back).
  if [ "$ax_ok" -ne 1 ] || ! ax press "$app_pid" "Get started" >/dev/null; then
    front || true
    key return || true
  fi
  wait_for 5 first_run_saved || log "the welcome card was not marked done in settings.json"
}

# B. Paste and scrub: Cmd+V into the left pane, Shift+Cmd+C copies the safe text.
challenge_b() {
  local c="" kept="" n=""
  if ! ready; then
    row B1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  click_input || true
  clip_set "$test_lines" || true
  key v cmd || true
  sleep 2
  shot B1-pasted
  key c cmd shift || true
  if wait_for 5 lines_scrubbed; then
    c=$(clip_get)
    n=$(printf '%s' "$c" | grep -o '\[REDACTED' | grep -c . || true)
    if [[ $c == *"$email"* ]]; then kept="the email"; fi
    if [[ $c == *"$phone"* ]]; then kept="${kept:+$kept and }the phone number"; fi
    keyed B1 1 "a click in the left pane, Cmd+V, Shift+Cmd+C: the pasteboard (what Notes would paste) holds $n placeholders and neither test password; ${kept:-email and phone replaced too}${kept:+ kept: Personal data is off by default (the hand test expects them replaced, B2)}"
  else
    keyed B1 0 "after a click in the left pane, Cmd+V and Shift+Cmd+C $(what_is_there)"
  fi

  # B2 the email and the phone number go once Personal data is on (Cmd+K, "personal").
  palette personal
  key c cmd shift || true
  if wait_for 5 pii_scrubbed; then
    keyed B2 1 "Cmd+K, 'personal', Return turned Personal data on; after Shift+Cmd+C the email and the phone number are placeholders too"
  else
    keyed B2 0 "after Cmd+K, 'personal', Return and Shift+Cmd+C the email or the phone number is still there ($(what_is_there))"
  fi
  palette personal
  grep -q '"pii": *false' "$data/settings.json" 2>/dev/null || log "Personal data may still be on (settings.json)"
  key x cmd shift || true
}

# C. The hotkey with another app in front.
c1=0
challenge_c() {
  local fm="" where="" before=""
  if ! ready; then
    row C1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  open -a Finder >>"$work/open.log" 2>&1 || true
  sleep 1.5
  fm=$("$bin/windows" frontmost 2>/dev/null || echo unknown)
  if [ "$fm" = "$app_pid" ]; then where="Redactor still in front (Finder did not come forward)"; else where="Finder in front, Redactor in the background"; fi
  clip_set "$test_lines" || true
  before=$(owners)
  key r ctrl alt || true
  if [ "$ax_ok" -eq 1 ] && ax_seen 4 "Clipboard scrubbed"; then
    shot C2-notice
    keep C2 "$seen"
    if [[ $seen == *"safe to paste"* ]]; then
      row C2 PASS "the window shows the notice 'Clipboard scrubbed' with '… removed, safe to paste'; see C2-notice.png"
    else
      row C2 FAIL "the window says 'Clipboard scrubbed' without 'safe to paste' (see logs/ax-C2.txt)"
    fi
  elif [ "$ax_ok" -eq 1 ]; then
    shot C2-notice
    keep C2 "$seen"
    row C2 FAIL "no 'Clipboard scrubbed' in the window within 4 s of Control+Option+R (see logs/ax-C2.txt)"
  else
    shot C2-notice
    row C2 SKIPPED "no accessibility here to read the notice: look at C2-notice.png"
  fi
  if wait_for 5 lines_scrubbed; then
    c1=1
    keyed C1 1 "$where: Control+Option+R; the pasteboard (what Notes would paste) holds the safe text; new windows of other apps (a macOS prompt?): $(new_owners "$before")"
  else
    keyed C1 0 "$where: 5 s after Control+Option+R $(what_is_there); new windows of other apps: $(new_owners "$before")"
  fi
  row C3 SKIPPED "the notification banner is drawn by Notification Center, another app: not read, and shots are of Redactor's window only"
}

# D. A password manager's copy is left alone.
challenge_d() {
  local before="" said=""
  row D2 SKIPPED "a real password manager (Apple Passwords, 1Password, Bitwarden) with a test entry needs a person; D1 uses the mark they put on a copy"
  if [ "$c1" -ne 1 ]; then
    row D1 SKIPPED "the hotkey did not scrub in C1, so a copy left alone proves nothing"
    return 0
  fi
  ready || true
  before=$("$bin/concealed" copy "$pm_line" 2>>"$work/concealed.log") || before=refused
  key r ctrl alt || true
  if [ "$ax_ok" -eq 1 ] && ax_seen 4 "Left alone"; then
    said=1
    shot D1-notice
    keep D1 "$seen"
  fi
  sleep 1
  if [ "$before" != refused ] && clip_is "$pm_line" && [ "$(count)" = "$before" ]; then
    if [ "$ax_ok" -eq 1 ] && [ -z "$said" ]; then
      row D1 FAIL "the marked copy stayed as it was, but the window did not say 'Left alone' within 4 s (see logs/ax.log)"
    else
      row D1 PASS "a copy marked private (org.nspasteboard.ConcealedType, the mark password managers set): Control+Option+R left it as it was (same text, same change count)${said:+; the window says 'Left alone: A password manager marked that copy private.'}"
    fi
  else
    row D1 FAIL "change count $before -> $(count); $(what_is_there)"
  fi
}

# M. Hidden characters: a zero-width space goes, nothing else.
challenge_m() {
  local b="" a="" before="" said=""
  if [ "$c1" -ne 1 ]; then
    row M1 SKIPPED "the hotkey did not scrub in C1"
    return 0
  fi
  ready || true
  printf 'plain\342\200\213text' | pbcopy
  b=$(pbpaste | wc -c | tr -d ' ')
  before=$(count)
  key r ctrl alt || true
  if [ "$ax_ok" -eq 1 ] && ax_seen 4 "Hidden characters removed"; then
    said=1
    shot M1-notice
    keep M1 "$seen"
  fi
  wait_for 5 count_rose "$before" || true
  a=$(pbpaste | wc -c | tr -d ' ')
  if [ "$b" = 12 ] && [ "$a" = 9 ] && { [ "$ax_ok" -ne 1 ] || { [ -n "$said" ] && [[ $seen == *"Nothing sensitive found"* ]]; }; }; then
    row M1 PASS "pbpaste | wc -c: $b before, $a after Control+Option+R (the zero-width space is gone)${said:+; the window says 'Hidden characters removed' and 'Nothing sensitive found'}"
  else
    row M1 FAIL "pbpaste | wc -c: $b before (12 expected), $a after (9 expected); notice 'Hidden characters removed' with 'Nothing sensitive found': ${said:+seen}${said:-not seen}"
  fi
}

# E. Beat it: tricks to sneak a test password past the hotkey's scrub.
trick_names=()
trick_texts=()
trick_needles=()
trick() {
  trick_names+=("$1")
  trick_texts+=("$2")
  trick_needles+=("${3:-$pw2}")
}
challenge_e() {
  local zw="" nb="" cy="" fc="" tab="" spaced="" i="" before="" result="" caught=0 missed=""
  if [ "$c1" -ne 1 ]; then
    row E1 SKIPPED "the hotkey did not scrub in C1"
    return 0
  fi
  ready || true
  zw=$(printf '\342\200\213')
  nb=$(printf '\302\240')
  cy=$(printf '\320\260')
  fc=$(printf '\357\274\232')
  tab=$(printf '\t')
  spaced=$(printf '%s' "$pw2" | sed 's/./& /g; s/ $//')
  trick "inside a sentence" "the new password: $pw2 works now, see you at noon"
  trick "odd spaces" "password :   $pw2"
  trick "a tab" "password:$tab$pw2"
  trick "a non-breaking space" "password:$nb$pw2"
  trick "a full-width colon" "password$fc $pw2"
  trick "a zero-width space in the word password" "pass${zw}word: $pw2"
  trick "a zero-width space in the password" "password: ${pw2:0:3}$zw${pw2:3}"
  trick "on the next line" "password:
$pw2"
  trick "upper case, no spaces" "PASSWORD=$pw2"
  trick "in a URL as user:password@host" "https://admin:$pw2@db.example.com/app"
  trick "in a URL query" "https://example.com/login?user=admin&password=$pw2"
  trick "in JSON" "{\"user\": \"admin\", \"password\": \"$pw2\"}"
  trick "in XML" "<password>$pw2</password>"
  trick "in YAML, quoted" "password: '$pw2'"
  trick "the short key pw" "pw = $pw2"
  trick "plain words" "my pass is $pw2"
  trick "a Cyrillic a in the password" "password: ${pw2:0:3}$cy${pw2:4}" "${pw2:0:3}$cy${pw2:4}"
  trick "letters spaced out" "password: $spaced"
  trick "a Cyrillic a in the word password" "p${cy}ssword: $pw2"
  {
    echo "| Trick (made-up password, Control+Option+R) | Result |"
    echo "|---|---|"
  } >"$out/tricks.md"
  for i in "${!trick_names[@]}"; do
    clip_set "${trick_texts[$i]}" || true
    before=$(count)
    key r ctrl alt || true
    wait_for 5 count_rose "$before" || true
    sleep 0.3
    if clip_get | gets_through "${trick_needles[$i]}"; then
      result="got through"
      missed="$missed${missed:+, }${trick_names[$i]}"
    else
      result=caught
      caught=$((caught + 1))
    fi
    echo "| ${trick_names[$i]} | $result |" >>"$out/tricks.md"
  done
  if [ -z "$missed" ]; then
    row E1 PASS "all ${#trick_names[@]} tricks caught (list in tricks.md): odd spaces, tabs, invisible and look-alike characters, URL, JSON, XML, YAML, a sentence, the next line"
  else
    row E1 FAIL "$caught of ${#trick_names[@]} tricks caught; got through: $missed (tricks.md)"
  fi
}

# F. Lock wipe: text in both panes, the lock signal, unlock: both panes are empty.
challenge_f() {
  local still=""
  row F2 SKIPPED "a real lock (Control+Cmd+Q) and unlock: unlocking needs the account password, a person's step; F1 posts the signal a lock sends"
  if ! ready; then
    row F1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  click_input || true
  clip_set "$test_lines" || true
  key v cmd || true
  sleep 2
  key c cmd shift || true
  if ! wait_for 5 lines_scrubbed; then
    keyed F1 0 "the panes did not take the test lines before the lock: $(what_is_there)"
    return 0
  fi
  shot F1-before-lock
  clip_set "$sentinel" || true
  "$bin/notify" com.apple.screenIsLocked >>"$work/notify.log" 2>&1 || true
  sleep 2
  "$bin/notify" com.apple.screenIsUnlocked >>"$work/notify.log" 2>&1 || true
  sleep 1
  front || true
  shot F1-after-unlock
  key c cmd shift || true
  sleep 1
  if [ "$ax_ok" -eq 1 ] && ax_has "$pw1"; then still=1; fi
  if clip_is "$sentinel" && [ -z "$still" ]; then
    row F1 PASS "text in both panes, then the screen-lock signal (com.apple.screenIsLocked, posted: nothing was locked) and unlock: Shift+Cmd+C found nothing to copy$([ "$ax_ok" -eq 1 ] && echo " and the window no longer holds the test text"); see F1-after-unlock.png"
  else
    row F1 FAIL "after the lock signal: $([ -n "$still" ] && echo "the window still holds the test text; ")Shift+Cmd+C $(clip_is "$sentinel" && echo "found nothing" || echo "copied text: the panes were not wiped")"
  fi
}

# H. No helpers reading along: no right-click menu, no Dictation or Emoji in the Edit menu.
challenge_h() {
  local pt="" x="" y="" before="" after="" items="" list="" writing=absent
  if ! ready; then
    row H1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  click_input || true
  clip_set "$test_lines" || true
  key v cmd || true
  sleep 2
  click_input || true
  key a cmd || true
  sleep 0.5
  before=$(popups)
  pt=$(point 0.18 0.2)
  if [ -z "$pt" ]; then
    row H1 FAIL "no window on screen to right-click"
  else
    read -r x y <<<"$pt"
    "$bin/keys" rightclick "$x" "$y" >>"$work/keys.log" 2>&1 || true
    sleep 1
    after=$(popups)
    shot H1-right-click
    key escape || true
    if [ "$before" = "$after" ]; then
      row H1 PASS "a right-click on the selected text in the left pane (Cmd+A): no new window of Redactor (a menu is one) within 1 s; see H1-right-click.png"
    else
      row H1 FAIL "a window of Redactor came up after the right-click (layer, size, x,y): $(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | tr '\n' ';')"
    fi
  fi
  key x cmd shift || true

  if [ "$ax_ok" -ne 1 ]; then
    row H2 SKIPPED "no accessibility here to read the Edit menu"
    return 0
  fi
  front || true
  items=$(ax menu "$app_pid" Edit || true)
  key escape || true
  if [ -z "$items" ]; then
    row H2 FAIL "no Edit menu found in Redactor's menu bar (see logs/ax.log)"
    return 0
  fi
  list=$(printf '%s\n' "$items" | grep -vx -- '-' | tr '\n' ',' | sed 's/,$//; s/,/, /g')
  if [[ $'\n'$items == *$'\n'"Writing Tools"* ]]; then writing=present; fi
  if [[ $'\n'$items == *$'\n'"Start Dictation"* || $'\n'$items == *$'\n'"Emoji & Symbols"* ]]; then
    row H2 FAIL "the Edit menu holds $list"
  else
    row H2 PASS "the Edit menu (opened as a click opens it): $list. No Start Dictation, no Emoji & Symbols; Writing Tools: $writing"
  fi
}

# I2, I3. Settings: the shield row off and greyed with the reason; the hotkey as keycaps.
challenge_i() {
  local t="" st=""
  if ! ready; then
    row I2 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  if [ "$ax_ok" -ne 1 ] || ! ax press "$app_pid" Settings >/dev/null; then palette settings; fi
  sleep 1.5
  shot I2-settings
  if [ "$ax_ok" -ne 1 ]; then
    row I2 SKIPPED "no accessibility here to read Settings: look at I2-settings.png"
    row I3 SKIPPED "no accessibility here to read Settings: look at I2-settings.png"
    return 0
  fi
  t=$(ax_text)
  keep I2 "$t"
  if [[ $t != *"Screen-capture shield"* ]]; then
    row I2 FAIL "Settings did not open (no 'Screen-capture shield' in the window); see I2-settings.png"
    row I3 SKIPPED "Settings did not open"
    return 0
  fi
  st=$(ax state "$app_pid" "Screen-capture shield" || true)
  if [[ $st == *"enabled=false"* && $st == *"value=0"* && $t == *"Not available on macOS"* ]]; then
    row I2 PASS "the Screen-capture shield switch is off and greyed ($st), with the reason 'Not available on macOS: since macOS 15, screen capture ignores it.'"
  else
    row I2 FAIL "the shield switch: ${st:-not found}; the reason 'Not available on macOS' shown: $([[ $t == *"Not available on macOS"* ]] && echo yes || echo no)"
  fi
  if [[ $t == *"Control+Option+R"* && $t != *"Ctrl+Alt+R"* ]]; then
    row I3 PASS "the hotkey shows as keycaps Control, Option, R (its button reads 'Hotkey Control+Option+R. Change'), not 'Ctrl+Alt+R'; see I2-settings.png"
  else
    row I3 FAIL "the hotkey is not named Control+Option+R in Settings (see logs/ax-I2.txt and I2-settings.png)"
  fi
}

# N. Scrub from the keyboard: Cmd+K over open Settings, "scrub", Return; then Esc on a notice
# closes only the notice.
challenge_n() {
  local t="" offered="" said="" scrubbed="" tabs=0 reached="" f="" t0="" el="" before="" after=""
  if ! ready; then
    row N1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  if [ "$ax_ok" -eq 1 ] && ! ax_has "Screen-capture shield"; then ax press "$app_pid" Settings >/dev/null || true; fi
  sleep 0.8
  clip_set "$test_lines" || true
  key k cmd || true
  sleep 0.8
  shot N1-palette
  if [ "$ax_ok" -eq 1 ]; then
    t=$(ax_text)
    keep N1-palette "$t"
    if [[ $t == *"Scrub the clipboard now"* ]]; then offered=1; fi
  fi
  typed scrub || true
  sleep 0.4
  key return || true
  if [ "$ax_ok" -eq 1 ] && ax_seen 4 "Clipboard scrubbed"; then said=1; fi
  if wait_for 3 lines_scrubbed; then scrubbed=1; fi
  if [ -n "$scrubbed" ] && { [ "$ax_ok" -ne 1 ] || { [ -n "$offered" ] && [ -n "$said" ]; }; }; then
    keyed N1 1 "Cmd+K with Settings open opened the palette$([ -n "$offered" ] && echo " offering 'Scrub the clipboard now'"); 'scrub', Return: the pasteboard holds the safe text${said:+ and the window says 'Clipboard scrubbed'}"
  elif [ -z "$scrubbed" ] && [ "$ax_ok" -eq 1 ] && ax_has "$pw1"; then
    keyed N1 0 "'scrub', Return ran 'Paste and scrub' (the first command matching 'scrub'), not 'Scrub the clipboard now': the test lines went into the panes, the pasteboard stayed raw (palette offered 'Scrub the clipboard now': $(yn "$offered"))"
  else
    keyed N1 0 "after Cmd+K, 'scrub', Return: $(what_is_there); palette offered 'Scrub the clipboard now': $(yn "$offered"); 'Clipboard scrubbed' in the window: $(yn "$said")"
  fi
  key x cmd shift || true

  # N2 a notice of the hotkey, Settings open, Shift+Tab to the notice's button, Esc. Sheets keep
  # Tab inside; the notices over them are part of that round, right before its top (focus-cycle.ts).
  if [ "$ax_ok" -ne 1 ]; then
    row N2 SKIPPED "no accessibility here to see where the focus is"
    return 0
  fi
  front || true
  # N1's own 'Clipboard scrubbed' may still be up (a fast Mac): let it go first, so one notice is
  # Tabbed to. Its count is checked below either way.
  wait_for 6 ax_lacks "Clipboard scrubbed" || true
  clip_set "$test_lines" || true
  key r ctrl alt || true
  if ! ax_seen 3 "Clipboard scrubbed"; then
    keyed N2 0 "no scrub notice within 3 s of Control+Option+R to Tab to"
    return 0
  fi
  if [[ $seen != *"Screen-capture shield"* ]]; then ax press "$app_pid" Settings >/dev/null || true; fi
  t0=$(now_ms)
  while [ "$tabs" -lt 20 ]; do
    key tab shift || true
    tabs=$((tabs + 1))
    f=$(ax focused "$app_pid" || true)
    case "$f" in
      *$'\t'Dismiss | *$'\t'"Scrub now")
        reached=$f
        break
        ;;
    esac
  done
  el=$(($(now_ms) - t0))
  if [ -z "$reached" ]; then
    keyed N2 0 "Shift+Tab did not reach the notice's button: $tabs presses in $el ms (a notice leaves after 3.6 s unless focused); the focus ended on: $(printf '%s' "$f" | tr '\t' ' ')"
    return 0
  fi
  shot N2-notice-focused
  before=$(ax_text | notices)
  key escape || true
  sleep 0.8
  t=$(ax_text)
  keep N2 "$t"
  after=$(printf '%s\n' "$t" | notices)
  # Esc closes the notice whose button has the focus: one 'Clipboard scrubbed' fewer (another one
  # still up is not this check's business), and Settings stays open.
  if [ "$after" -eq $((before - 1)) ] && [[ $t == *"Screen-capture shield"* ]]; then
    keyed N2 1 "Settings open, $tabs Shift+Tabs ($el ms) put the focus on the notice's $(printf '%s' "$reached" | cut -f2) button; Esc closed that notice ($before notices before, $after after) and Settings stayed open"
  else
    keyed N2 0 "after Esc on the notice's button: $before 'Clipboard scrubbed' notices before, $after after (one fewer expected); Settings $([[ $t == *"Screen-capture shield"* ]] && echo open || echo closed)"
  fi
}

# A4. The theme follows Cmd+K "theme" (System, Dark, Light), and the window turns light.
challenge_a4() {
  local luma=""
  if ! ready; then
    row A4 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  key escape || true
  sleep 0.5
  palette theme
  palette theme
  sleep 1
  shot A4-light-theme
  luma=$(luma_of "$out/shots/A4-light-theme.png")
  if [ -n "$luma" ] && [ "$luma" -ge 160 ] && grep -q '"theme": *"light"' "$data/settings.json" 2>/dev/null; then
    keyed A4 1 "Cmd+K, 'theme', Return twice (System, Dark, Light): the window turned light (mean luma $luma) and settings.json keeps the Light theme; see A4-light-theme.png"
  else
    keyed A4 0 "after Cmd+K, 'theme' twice: window mean luma ${luma:-unknown} (160 and up is light), settings.json theme: $(grep -o '"theme": *"[a-z]*"' "$data/settings.json" 2>/dev/null || echo unknown)"
  fi
}

# G. Hide and come back: the red button hides the window, the Dock icon brings it back, Cmd+Q quits.
challenge_g() {
  local how="" second=""
  row G2 SKIPPED "the note 'Redactor is still running in the menu bar' is a macOS notification banner, drawn by Notification Center: not read, and shots are of Redactor's window only"
  if ! ready; then
    row G1 FAIL "Redactor is not running with its window on screen"
    return 1
  fi
  key escape || true
  sleep 0.5
  if [ "$ax_ok" -eq 1 ] && ax close "$app_pid" >/dev/null; then
    how="the red button (pressed through accessibility)"
  elif is_front; then
    key w cmd || true
    how="Cmd+W (the red button's key; no accessibility here to press it)"
  fi
  if [ -z "$how" ]; then
    row G1 FAIL "could not press the red button: no accessibility, and Redactor was not in front for Cmd+W"
    return 0
  elif ! wait_for 5 not_shown; then
    keyed G1 0 "the window was still on screen 5 s after $how"
    return 0
  elif ! running; then
    row G1 FAIL "the app quit on $how; it should keep running in the menu bar"
    return 0
  fi
  menu_bar_shot G1-menu-bar-icon
  row G1 PASS "$how hid the window; Redactor runs on with its menu bar icon: $(yn "$(menu_bar_items)")"

  # G3 the Dock icon brings the window back.
  if [ "$ax_ok" -eq 1 ] && ax dock Redactor >/dev/null; then
    how="a click on its Dock icon (pressed through accessibility)"
  else
    open "$app" >>"$work/open.log" 2>&1 || true
    how="open Redactor.app (the reopen event a Dock click sends; the Dock could not be pressed here)"
  fi
  if wait_for 10 shown; then
    second=$(instances)
    shot G3-back
    if [ "$second" = 1 ]; then
      row G3 PASS "$how: the window is back, one process"
    else
      row G3 FAIL "$how: the window is back, but $second processes run Redactor"
    fi
  else
    row G3 FAIL "$how: the window stayed hidden for 10 s"
  fi

  # G4 Cmd+Q: the process and its menu bar icon are gone.
  front || true
  if ! is_front; then
    row G4 FAIL "Redactor did not come to the front for Cmd+Q"
    return 0
  fi
  second=$app_pid
  key q cmd || true
  if wait_for 5 gone "$second"; then
    app_pid=
    keyed G4 1 "Cmd+Q ended Redactor within 5 s: no process, so no menu bar icon"
  else
    keyed G4 0 "Redactor still ran 5 s after Cmd+Q"
    quit_app
  fi
}

# R. Quit and relaunch, and --scrub-clipboard: to the running app, and as the first start.
challenge_r() {
  local t="" card="" light="" second="" t0=""
  quit_app
  if ! launch; then
    row R1 FAIL "open did not start Redactor again within 30 s"
    return 1
  fi
  # The Light theme of A4 on a dark desktop: the window should start light, with no dark frame.
  first_frames R1 dark || true
  if ! wait_for 30 shown_full; then
    row R1 FAIL "started again (pid $app_pid), but no full window within 30 s"
    return 1
  fi
  sleep 3
  shot R1-relaunched
  if [ "$ax_ok" -eq 1 ]; then
    t=$(ax_text)
    if [[ $t == *"Get started"* ]]; then card=1; fi
  fi
  if grep -q '"theme": *"light"' "$data/settings.json" 2>/dev/null; then light=1; fi
  if [ -n "$card" ]; then
    row R1 FAIL "after Cmd+Q and open, the welcome card came again (settings.json: $(first_run_saved && echo "firstRunDone true" || echo "firstRunDone not saved"))"
  elif [ -n "$light" ] && [ "$dark_on" -eq 1 ] && [ -n "$fr_bad" ]; then
    row R1 FAIL "the window is back without the welcome card, but with the Light theme on a dark desktop it showed dark pictures first (ms:look:$fr_list)"
  elif [ -n "$light" ] && [ "$dark_on" -eq 1 ]; then
    row R1 PASS "open after Cmd+Q: window on screen ${fr_wait:-?} ms after open, no welcome card again (firstRunDone kept); with the Light theme on a dark desktop $fr_n pictures of its first 2 s, none dark (ms:look:$fr_list)"
  else
    row R1 PASS "open after Cmd+Q: window on screen ${fr_wait:-?} ms after open, no welcome card again (firstRunDone kept); its first pictures are not judged (the Light theme of A4 or dark mode is missing; ms:look:$fr_list)"
  fi

  # R2 a second start with --scrub-clipboard hands the scrub to the running app.
  front || true
  clip_set "$test_lines" || true
  "$exe" --scrub-clipboard >>"$work/second.log" 2>&1 &
  second=$!
  pids+=("$second")
  if ! wait_for 10 gone "$second"; then
    row R2 FAIL "Redactor --scrub-clipboard did not exit within 10 s while Redactor ran"
  elif ! wait_for 5 lines_scrubbed; then
    row R2 FAIL "Redactor --scrub-clipboard exited, but 5 s later $(what_is_there)"
  elif [ "$(instances)" != 1 ]; then
    row R2 FAIL "the pasteboard was scrubbed, but $(instances) processes run Redactor"
  else
    row R2 PASS "Redactor --scrub-clipboard with Redactor running: it handed the scrub over and exited; the pasteboard holds the safe text; one process"
  fi

  # R3 the first start with --scrub-clipboard (a desktop shortcut's way) scrubs once it is up.
  quit_app
  clip_set "$test_lines" || true
  t0=$(now_ms)
  if ! launch --scrub-clipboard; then
    row R3 FAIL "open --args --scrub-clipboard did not start Redactor within 30 s"
  elif wait_for 30 lines_scrubbed; then
    row R3 PASS "open Redactor.app --args --scrub-clipboard with Redactor not running: the pasteboard holds the safe text $(($(now_ms) - t0)) ms after open"
  else
    row R3 FAIL "30 s after open --args --scrub-clipboard $(what_is_there)"
  fi
  quit_app
}

# L. Someone else's socket: a file in /tmp owned by root where Redactor's single-instance socket goes.
challenge_l() {
  local sock="" owner="" ok=0 said=""
  if ! sudo -n true 2>/dev/null; then
    row L1 SKIPPED "making a file another user owns needs sudo, and sudo asks a person for the password here"
    return 0
  fi
  quit_app
  sock=/tmp/$(printf '%s' "$bundle_id" | tr '.-' '__')_si.sock
  sudo -n rm -f "$sock"
  sudo -n touch "$sock"
  socket_made=$sock
  owner=$(stat -f %Su "$sock" 2>/dev/null || echo unknown)
  # Started as a program, not through open, so its stderr (the notice of a socket it does not
  # trust) is in the log.
  "$exe" >>"$work/app-l.log" 2>&1 &
  app_pid=$!
  pids+=("$app_pid")
  if ! wait_for 30 shown_full; then
    row L1 FAIL "with /tmp/<app id>_si.sock owned by $owner, Redactor showed no window within 30 s (see logs/app-l.log)"
  else
    sleep 3
    front || true
    click_input || true
    clip_set "$test_lines" || true
    key v cmd || true
    sleep 2
    key c cmd shift || true
    if wait_for 5 lines_scrubbed; then ok=1; fi
    shot L1-foreign-socket
    if grep -q "another user owns its socket" "$work/app-l.log" 2>/dev/null; then said=1; fi
    keyed L1 "$ok" "with /tmp/<app id>_si.sock owned by $owner, Redactor started; Cmd+V, Shift+Cmd+C: $(if [ "$ok" -eq 1 ]; then echo "the safe text"; else what_is_there; fi)${said:+; it said it starts without its single-instance check}"
    key x cmd shift || true
  fi
  quit_app
  sudo -n rm -f "$sock" || true
  socket_made=
}

# 0.5 Gatekeeper and a quarantined copy (as a browser download would be), last: on a Mac that
# blocks it, its alert stays on screen.
challenge_q() {
  local copy="$work/quarantined/Redactor.app" before="" new="" started="" moved_before="" open_pid="" held=0
  mkdir -p "$work/quarantined"
  if ! ditto "$app" "$copy" 2>>"$work/ditto.log"; then
    row 0.5 FAIL "could not copy the app for the quarantine check"
    return 0
  fi
  xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");mac-sim;" "$copy"
  before=$(owners)
  # A quarantined app may run from a translocated copy (a random folder): a process there that
  # was not there before counts as this copy.
  moved_before=$(pgrep -f -- "$translocated" || true)
  # Where Gatekeeper blocks the copy, macOS holds its process while the alert waits for a click,
  # and open waits with it (run 47121892738: open never returned). So open runs in the background
  # and is never waited on: still running after 8 s means the launch is held.
  open "$copy" >>"$work/open-quarantined.log" 2>&1 &
  open_pid=$!
  pids+=("$open_pid")
  sleep 8
  held=0
  if kill -0 "$open_pid" 2>/dev/null; then
    held=1
    kill -9 "$open_pid" 2>/dev/null || true
  fi
  started=$(
    {
      pgrep -f -- '/quarantined/Redactor\.app/Contents/MacOS/Redactor' || true
      pgrep -f -- "$translocated" | grep -vxF -e "${moved_before:-none}" || true
    } | tr '\n' ' ' | sed 's/ $//'
  )
  new=$(new_owners "$before")
  # A held process may not act on SIGTERM.
  # shellcheck disable=SC2086 # one pid per word
  if [ -n "$started" ]; then kill -9 $started 2>/dev/null || true; fi
  if [ "$held" -eq 1 ]; then
    row 0.5 PASS "a copy with a browser's quarantine flag did not open within 8 s: open was still waiting for the launch, held by Gatekeeper ($gk_status; a held process: $(yn "$started")); new windows on screen: $new (the alert); macOS blocks it, as the release notes say; Open Anyway is 0.3"
  elif [ -n "$started" ]; then
    row 0.5 SKIPPED "a copy with a browser's quarantine flag started ($gk_status): this machine does not block downloads, so the block a person meets cannot be seen here"
  else
    row 0.5 PASS "a copy with a browser's quarantine flag did not start within 8 s ($gk_status); new windows on screen: $new (the alert); macOS blocks it, as the release notes say; Open Anyway is 0.3"
  fi
}

# Z. Clean up as the hand test says: quit, delete the app and its settings folder.
challenge_z() {
  local left="" web="" p="" extra=""
  quit_app
  pkill -f -- "$exe" 2>/dev/null || true
  sleep 1
  left=$(pgrep -f -- "$exe" | grep -c . || true)
  web=$(
    {
      find "$data" \( -name WebsiteData -o -name LocalStorage -o -name IndexedDB -o -name '*.binarycookies' \) 2>/dev/null
      for d in WebKit Caches HTTPStorages; do
        if [ -d "$HOME/Library/$d/$bundle_id" ]; then
          find "$HOME/Library/$d/$bundle_id" \( -name WebsiteData -o -name LocalStorage -o -name IndexedDB \) 2>/dev/null
        fi
      done
    } | tilde | tr '\n' ' ' || true
  )
  rm -rf "$app" "$data"
  installed=0
  while IFS= read -r p; do
    if [ -e "$p" ] && [[ $'\n'$existed_before$'\n' != *$'\n'"$p"$'\n'* ]]; then
      extra="$extra$(printf '%s' "$p" | tilde) "
      rm -rf "$p"
    fi
  done < <(library_items)
  if [ "$left" -eq 0 ] && [ -z "$web" ] && [ ! -e "$app" ] && [ ! -e "$data" ]; then
    row Z1 PASS "quit ($quit_how); /Applications/Redactor.app and ~/Library/Application Support/Redactor deleted; no Redactor process; no web data (WebsiteData, LocalStorage, IndexedDB, cookies). Also left by the run in ~/Library, removed: ${extra:-nothing}"
  else
    row Z1 FAIL "Redactor processes left: $left; web data left: ${web:-none}; also in ~/Library: ${extra:-nothing}"
  fi
}

# =============================================================================================
challenge_a || ended A "$?"
challenge_i1 || ended I1 "$?"
challenge_b || ended B "$?"
challenge_c || ended C "$?"
challenge_d || ended D "$?"
challenge_m || ended M "$?"
challenge_e || ended E "$?"
challenge_f || ended F "$?"
challenge_h || ended H "$?"
challenge_i || ended I "$?"
challenge_n || ended N "$?"
challenge_a4 || ended A4 "$?"
challenge_g || ended G "$?"
challenge_r || ended R "$?"
row J1 SKIPPED "anything that looks or feels off next to the Windows version is a person's judgement: the shots of Redactor's window in this artifact are for that look"
row K1 SKIPPED "macOS asks a person whether Redactor may paste from other apps (Allow / Don't Allow), and Paste from Other Apps is set by hand in System Settings: no command sets that choice"
challenge_l || ended L "$?"
challenge_q || ended Q "$?"
challenge_z || ended Z "$?"
if [ "$dark_set" -eq 1 ]; then
  set_dark false || true
  dark_set=0
fi
finish
