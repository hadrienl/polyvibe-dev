#!/bin/bash
# The real AppImage (#513), mounted by its own runtime, under Xvfb and a window manager, in a home of
# its own holding the sessions a Mac wrote:
#   1. opened, it shows them, is in the menu, valid, and starts from there; it knows its version;
#   2. opened again as it was, nothing of the desktop's is written again;
#   3. replaced by the next version while its terminal host runs, that host goes on; opened, the new
#      one shows the same sessions, and the entry has followed;
#   4. `--uninstall` takes the entry and the icon back, and leaves the data.
#
# Usage: appimage-linux.sh <AppImage> <next version's AppImage> <next version> <output folder>
set -euo pipefail
if [[ -z "${APPIMAGE_IN_SESSION:-}" ]]; then
  APPIMAGE_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
repository=$(realpath "$(dirname "$0")/../..")
first=$(realpath "$1")
next=$(realpath "$2")
version=$3
mkdir -p "$4"
output=$(realpath "$4")
work=$(mktemp -d)
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND"' ERR
ok() { echo "OK: $1"; }

export HOME="$work/home" DISPLAY=:94 GDK_BACKEND=x11 VIBE_TERMINAL_HOST=off
unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME VIBE_DATA_DIRECTORY
share="$HOME/.local/share"
data="$share/com.hadrienl.VibeManager"
entry="$share/applications/com.hadrienl.VibeManager.desktop"
mkdir -p "$data" "$HOME/My apps"
chmod 700 "$data"
cp "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  "$data/sessions.json"
# A path with a space, as a person may have.
image="$HOME/My apps/Polyvibe.AppImage"
cp "$first" "$image"
chmod 755 "$image"

Xvfb :94 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:94 >"$output/metacity.log" 2>&1 &
pids+=($!)
sleep 1

# Opens Polyvibe with the command given, waits for its sessions, then closes its window.
open_and_close() {
  local name=$1 app content=
  shift
  local report="$output/report-$name.json"
  rm -f "$report"
  POLYVIBE_SHELL_REPORT="$report" "$@" >"$output/run-$name.log" 2>&1 &
  app=$!
  pids+=("$app")
  for _ in $(seq 1 600); do
    # Read once whole: Polyvibe writes it again as it goes, and it is empty for an instant.
    content=$(cat "$report" 2>/dev/null || true)
    [[ "$content" == *'"loaded" : true'* ]] && break
    kill -0 "$app" 2>/dev/null || { tail -n 40 "$output/run-$name.log"; return 1; }
    sleep 0.1
  done
  [[ "$content" == *'Persistance hors Mac'* ]]
  sleep 1
  import -window root "$output/screenshot-$name.png" || true
  wmctrl -c Polyvibe
  timeout 30 tail --pid="$app" -f /dev/null
  grep -q '"shutDown" *: *true' "$report"
}
# Foundation finds the logs' folder by the account's home, not by the HOME given here.
state=$(getent passwd "$(id -u)" | cut -d: -f6)/.local/state
known_version() { grep -rqsF "\"$version\"" "$share" "$HOME/.local/state" "$state"; }

open_and_close first "$image"
ok "the AppImage opens on the user's data"
desktop-file-validate "$entry"
grep -qxF "Exec=\"$image\"" "$entry"
grep -qxF "TryExec=$image" "$entry"
[[ -f "$share/icons/hicolor/scalable/apps/com.hadrienl.VibeManager.svg" ]]
[[ -f "$share/icons/hicolor/256x256/apps/com.hadrienl.VibeManager.png" ]]
ok "its menu entry and its icon are installed at the first launch"

stamp=$(stat -c '%i %Y' "$entry")
open_and_close again "$image"
[[ "$(stat -c '%i %Y' "$entry")" == "$stamp" ]]
ok "opened again, the entry is left as it is"

# The host the application leaves with its agents, started as it starts it: from the image.
host="$work/host"
mkdir -m 700 "$host"
"$image" --terminal-host "$host" >"$output/host.log" 2>&1 &
running=$!
pids+=("$running")
for _ in $(seq 1 40); do
  [[ "$(readlink "/proc/$running/exe" || true)" == */usr/bin/Polyvibe ]] && break
  sleep 0.1
done
cp "$next" "$image.new"
chmod 755 "$image.new"
mv -f "$image.new" "$image"
kill -0 "$running"
# Its code still read from the image that was there.
head -c 4 "/proc/$running/exe" | grep -q ELF
tail -c 1000 "/proc/$running/exe" >/dev/null
ok "the host goes on when the image is replaced"

before=$(sha256sum <"$data/sessions.json")
open_and_close next "$image"
grep -qxF "X-Polyvibe-Version=$version" "$entry"
ok "the next version opens on the same sessions, and the entry has followed"
known_version || { find "$HOME" "$state" -name "*.jsonl" -exec tail -n 5 {} +; false; }
ok "the application knows its version"

"$image" --uninstall
[[ ! -e "$entry" ]]
[[ -z "$(find "$share/icons" -name 'com.hadrienl.VibeManager.*')" ]]
[[ -s "$data/sessions.json" ]]
echo "sessions.json before: $before after: $(sha256sum <"$data/sessions.json")"
grep -q 'Persistance hors Mac' "$data/sessions.json"
ok "uninstalled, the data stays"
