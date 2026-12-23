#!/bin/bash
# The packaged Polyvibe on a distribution as it comes (#513), as root in its container: only the
# packages Polyvibe declares are installed (Scripts/linux/system-libraries.txt), every library is found
# (`ldd`), and the window opens under Xvfb on the sessions a Mac wrote and stays while it fetches the
# models' prices, its first request, through the distribution's own curl. No desktop runs here: that
# the menu shows the entry and its icon is left to a real machine (#518).
#
# Usage: distribution-linux.sh <repository> <package folder>
set -euo pipefail
repository=$1
package=$2
. /etc/os-release
echo "== $PRETTY_NAME"
log=$(mktemp)
install() {
  if command -v apt-get >/dev/null; then
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      libgtk-4-1 libsecret-1-0 libcurl4t64 xvfb dbus dbus-x11
  else
    # GTK opens libGLESv2 while it runs, which Fedora's desktops have and its container does not.
    dnf install -y --setopt=install_weak_deps=False gtk4 libsecret libcurl libglvnd-gles \
      xorg-x11-server-Xvfb dbus-daemon
  fi
}
for attempt in 1 2 3; do
  install >"$log" 2>&1 && break
  if [[ "$attempt" == 3 ]]; then tail -n 30 "$log"; exit 1; fi
  sleep $((attempt * 10))
done

"$repository/Scripts/linux/check-libraries.sh" "$package/Polyvibe"

data=$(mktemp -d)
cp "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  "$data/sessions.json"
report="$data/report.json"
Xvfb :99 -screen 0 1400x900x24 >/dev/null 2>&1 &
sleep 2
DISPLAY=:99 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off \
  POLYVIBE_SHELL_REPORT="$report" dbus-run-session -- "$package/Polyvibe" >"$log" 2>&1 &
app=$!
for _ in $(seq 1 900); do
  if grep -q '"loaded" *: *true' "$report" 2>/dev/null; then
    # The prices are kept in the data folder once fetched, and the request's session ended.
    for _ in $(seq 1 300); do
      [[ -s "$data/Prices/model-prices.json" ]] && break
      kill -0 "$app" 2>/dev/null || break
      sleep 0.1
    done
    sleep 2
    if ! kill -0 "$app" 2>/dev/null || [[ ! -s "$data/Prices/model-prices.json" ]]; then break; fi
    echo "OK: the window opens, shows the sessions and fetches the prices"
    exit 0
  fi
  kill -0 "$app" 2>/dev/null || break
  sleep 0.1
done
tail -n 40 "$log"
echo "FAILED: the window did not open, or did not stay"
exit 1
