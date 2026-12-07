#!/bin/bash
# Checks this Mac, then builds and installs Intermission. Safe to run again at any point.
#
#   scripts/setup.sh check      what's needed and what's missing; changes nothing
#   scripts/setup.sh install    check, build, then install or update the app
#   scripts/setup.sh rollback   put back the app that was installed before this one
#   scripts/setup.sh status     what is installed, and whether it's running
#
# It writes the app (~/Applications/Intermission.app) and, beside your settings in
# ~/Library/Application Support/Intermission, the app it replaced and a note of the version
# installed. It downloads nothing, needs no password, and never touches your settings,
# your saves or your Ghostty configuration.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

app="${INTERMISSION_APP:-$HOME/Applications/Intermission.app}"
data="$HOME/Library/Application Support/Intermission"
previous="$data/previous-app"
record="$data/installed.txt"
version="$(cat VERSION)"

at_least() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$2" ]; }
ok() { printf '  ok       %s\n' "$1"; }
note() { printf '  note     %s\n' "$1"; }
missing() { printf '  MISSING  %s\n' "$1"; failed=1; }

find_python() {
  local python
  for python in "$HOME/.local/bin/python3" /opt/homebrew/bin/python3 /usr/local/bin/python3 /Library/Developer/CommandLineTools/usr/bin/python3; do
    if [ -x "$python" ] && "$python" -c 'import sys; assert sys.version_info >= (3, 9)' 2>/dev/null; then echo "$python"; return; fi
  done
  return 1
}

find_claude() {
  local claude
  for claude in "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
    if [ -x "$claude" ]; then echo "$claude"; return; fi
  done
  return 1
}

check() {
  failed=0
  echo "Intermission $version needs:"
  local macos ghostty found python claude config
  macos="$(sw_vers -productVersion)"
  if at_least "$macos" 13.0; then ok "macOS $macos"; else missing "macOS 13 or later (this is $macos)"; fi

  ghostty=""
  for found in /Applications/Ghostty.app "$HOME/Applications/Ghostty.app"; do [ -d "$found" ] && ghostty="$found" && break; done
  if [ -z "$ghostty" ]; then
    missing "Ghostty 1.4 or later, in Applications: https://ghostty.org/download"
  else
    found="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ghostty/Contents/Info.plist" 2>/dev/null || echo 0)"
    if at_least "$found" 1.4; then ok "Ghostty $found"; else missing "Ghostty 1.4 or later (this is $found)"; fi
  fi

  if (. scripts/tools.sh) >/dev/null 2>&1; then ok "a Swift compiler"; else missing "Apple's Command Line Tools: run xcode-select --install"; fi
  if python="$(find_python)"; then ok "Python 3.9 or later ($python)"; else missing "Python 3.9 or later (it comes with Apple's Command Line Tools)"; fi

  if ! claude="$(find_claude)"; then
    missing "Claude Code, as ~/.local/bin/claude, /opt/homebrew/bin/claude or /usr/local/bin/claude"
  elif "$claude" agents --json </dev/null 2>/dev/null | "${python:-/usr/bin/false}" -c 'import json, sys; assert isinstance(json.load(sys.stdin), list)' 2>/dev/null; then
    ok "Claude Code $("$claude" --version 2>/dev/null | cut -d' ' -f1)"
  else
    missing "a Claude Code that can list its sessions ('$claude agents --json' must work; try 'claude update')"
  fi

  if { cat "$HOME/.config/ghostty/"config{,.ghostty} "$HOME/Library/Application Support/com.mitchellh.ghostty/"config{,.ghostty} 2>/dev/null || true; } | grep -Eq '^\s*window-save-state\s*=\s*never'; then
    ok "Ghostty's own restore is off"
  else
    note "Ghostty may reopen empty tabs beside the ones Intermission restores. To turn that"
    note "off, add this line to Ghostty's configuration: window-save-state = never"
  fi
  return "$failed"
}

# Whether a process matching this is running: 0 yes, 1 no, 2 can't be told. Not knowing is
# never taken for no.
matching() { pgrep -U "$(id -u)" -f "$1" >/dev/null 2>&1 && return 0; [ $? -eq 1 ] && return 1; return 2; }
app_running() { matching "$app/Contents/MacOS/Intermission\$"; }
cant_tell() { echo "This Mac won't say what's running, so it isn't safe to go on. Nothing was changed." >&2; return 1; }

# A complete app that runs here, not a copy that stopped halfway.
valid() { codesign --verify --strict "$1" 2>/dev/null && "$1/Contents/MacOS/Intermission" --runtime-check >/dev/null 2>&1; }

# Started, and still running a few seconds later. With no desktop to open on (over ssh),
# that can't be tried.
start() {
  if ! launchctl print "gui/$(id -u)" >/dev/null 2>&1; then
    echo "There's no desktop to open it on here. Open it from one: $app"
    return 0
  fi
  open -g "$app" 2>/dev/null 9>&- || { sleep 2; open -g "$app" 9>&- || return 1; }
  sleep 4
  app_running
}

# quiesce APP: that copy asks the running app to quit. It refuses while it's saving,
# restarting or restoring.
quiesce() {
  local work="" result=0
  app_running || result=$?
  [ "$result" -ne 2 ] || { cant_tell; return 1; }
  if [ "$result" -eq 0 ]; then
    work="$("$1/Contents/MacOS/Intermission" --quit-if-idle "$app")" || result=$?
    case "$result" in
      0) for _ in $(seq 40); do result=0; app_running || result=$?; [ "$result" -eq 0 ] || break; sleep 0.25; done
         [ "$result" -ne 2 ] || { cant_tell; return 1; }
         [ "$result" -eq 1 ] || { echo "Intermission is taking too long to quit. Nothing was changed." >&2; return 1; } ;;
      1) echo "Not now: ${work}. Nothing was changed; run this again when it's done." >&2; return 1 ;;
      *) echo "Intermission didn't answer. Quit it from its menu, then run this again. Nothing was changed." >&2; return 1 ;;
    esac
  fi
  result=0
  matching 'session_control\.py (prepare|restart|resume|retry)' || result=$?
  case "$result" in
    0) echo "Not now: a session is still being saved, restarted or restored. Nothing was changed." >&2; return 1 ;;
    1) return 0 ;;
    *) cant_tell; return 1 ;;
  esac
}

# Replacing the app. The new one is copied beside the old and checked, then the two change
# places by renaming. While "$old" exists the new one hasn't proved itself, and recover()
# goes back to the old. An app has proved itself once it has started; only then is its
# record written, and only an app with a record takes the place of the one rollback returns
# to. An app without one is never thrown away either: it's put aside.
new="$app.new" old="$app.old"

write() { cp "$1" "$2.part" && mv -f "$2.part" "$2"; }

put_back() {
  rm -rf "$app" || return 1
  if [ -f "$record.old" ]; then write "$record.old" "$record" || return 1; else rm -f "$record"; fi
  mv "$old" "$app" && rm -f "$record.old"
}

keep_previous() {
  if [ ! -f "$record.old" ]; then
    local aside; aside="$(mktemp -d "$data/unrecorded-app-$(date +%Y%m%d)-XXXX")" && mv "$old" "$aside/app" || return 1
    echo "The app that was there had no record of its version, so it's kept apart from rollback. To return to it:"
    # Without the record too: what it describes isn't the app that comes back.
    echo "quit Intermission, then: rm -rf \"$app\" \"$record\" && ditto \"$aside/app\" \"$app\""
    return
  fi
  rm -rf "$previous.new" && mkdir -p "$previous.new" && cp "$record.old" "$previous.new/installed.txt" &&
    mv "$old" "$previous.new/app" && rm -f "$record.old" && finish_previous
}

finish_previous() {
  rm -rf "$previous.old" || return 1
  if [ -d "$previous" ]; then mv "$previous" "$previous.old" || return 1; fi
  mv "$previous.new" "$previous" && rm -rf "$previous.old"
}

recover() {
  rm -rf "$new" "$record.part" || return 1
  if [ -d "$old" ]; then
    rm -rf "$previous.new"
    if [ -d "$app" ]; then quiesce "$app" || return 1; fi
    put_back || return 1
    echo "An earlier run was interrupted, so the app from before it is back."
  elif [ -d "$previous.new/app" ]; then
    rm -f "$record.old"; finish_previous || return 1
  else
    rm -rf "$previous.new"
    if [ ! -d "$previous" ] && [ -d "$previous.old" ]; then mv "$previous.old" "$previous" || return 1; fi
    rm -rf "$previous.old" "$record.old"
  fi
}

# swap APP RECORD: that app takes the place of the one installed.
swap() {
  if ! ditto "$1" "$new" || ! valid "$new"; then
    rm -rf "$new"; echo "The app couldn't be copied into place. Nothing was changed." >&2; return 1
  fi
  quiesce "$new" || { rm -rf "$new"; return 1; }
  rm -f "$record.old" || return 1
  if [ -f "$record" ]; then write "$record" "$record.old" || return 1; fi
  if [ -d "$app" ]; then mv "$app" "$old" || return 1; fi
  rm -f "$record"
  if mv "$new" "$app" && start && write "$2" "$record"; then
    if [ -d "$old" ]; then keep_previous || return 1; fi
    return 0
  fi
  if [ -d "$old" ]; then
    quiesce "$app" || return 1
    put_back || return 1
    start || true
    echo "The new app didn't start, so the one from before is back." >&2
  else echo "It didn't start. Try opening it yourself: $app" >&2; fi
  return 1
}

# One run at a time, and whatever an interrupted one left is settled first. The lock is
# the kernel's, on a file this shell holds open, so it ends with this shell however it ends.
begin() {
  mkdir -p "$data" "$(dirname "$app")"
  exec 9>>"$data/setup.lock"
  "$(find_python)" -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null || { echo "Setup is already running." >&2; exit 1; }
  recover || exit 1
}

install() {
  check || { echo; echo "Nothing was changed. Install what's missing, then run this again."; exit 1; }
  begin
  echo; echo "Building…"
  local staged=".build/install/Intermission.app" commit changed=""
  rm -rf .build/install; mkdir -p .build/install
  INTERMISSION_BUILD_APP="$staged" bash scripts/build.sh > .build/install/build.log 2>&1 || {
    tail -20 .build/install/build.log; echo "The build failed, so nothing was changed. The whole log: $PWD/.build/install/build.log"; exit 1; }
  commit="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
  [ -z "$(git status --porcelain 2>/dev/null)" ] || changed=", with changes not committed"
  printf 'version %s\ncommit %s%s\nsource %s\n' "$version" "$commit" "$changed" "$PWD" > .build/install/installed.txt
  swap "$staged" .build/install/installed.txt || exit 1
  echo "Installed Intermission $version: $app"
}

rollback() {
  begin
  [ -d "$previous/app" ] || { echo "There's no earlier app to go back to."; exit 1; }
  local was; was="$(mktemp)"
  cp "$previous/installed.txt" "$was" 2>/dev/null || echo "version unknown" > "$was"
  swap "$previous/app" "$was" || exit 1
  echo "The app from before is back. Your settings and saves are unchanged. Running this again returns to the newer one."
}

status() {
  if [ -d "$app" ]; then cat "$record" 2>/dev/null || true; echo "app $app"; else echo "Not installed."; fi
  local result=0; app_running || result=$?
  case "$result" in 0) echo "running" ;; 1) echo "not running" ;; *) echo "can't tell whether it's running" ;; esac
}

[ -z "${INTERMISSION_SETUP_FUNCTIONS_ONLY:-}" ] || return 0
case "${1:-}" in
  check|install|rollback|status) "$1" ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
