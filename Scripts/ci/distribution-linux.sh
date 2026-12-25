#!/bin/bash
# The packaged Polyvibe on a distribution as it comes (#513), as root in its container: only the
# packages Polyvibe declares are installed (Scripts/linux/system-libraries.txt), every library is found
# (`ldd`), and the window opens under Xvfb on the sessions a Mac wrote and stays while it fetches the
# models' prices, its first request, through the distribution's own curl. No desktop runs here: that
# the menu shows the entry and its icon is left to a real machine (#518). Each step is said before it
# starts, so that the last one tells where a run stopped; distributions-linux.sh limits the whole.
#
# Usage: distribution-linux.sh <repository> <package folder>
set -euo pipefail
repository=$1
package=$2
. /etc/os-release
echo "== $PRETTY_NAME"
log=$(mktemp)
# The certificates too, which every desktop has and Ubuntu's container does not.
install() {
  if command -v apt-get >/dev/null; then
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      libgtk-4-1 libsecret-1-0 libcurl4t64 ca-certificates xvfb dbus dbus-x11
  else
    # GTK opens libGLESv2 while it runs, which Fedora's desktops have and its container does not.
    dnf install -y --setopt=install_weak_deps=False gtk4 libsecret libcurl libglvnd-gles \
      xorg-x11-server-Xvfb dbus-daemon
  fi
}
for attempt in 1 2 3; do
  echo "-- installing the packages, attempt $attempt of 3"
  install 2>&1 && break
  if [[ "$attempt" == 3 ]]; then echo "FAILED: the packages are not installed"; exit 1; fi
  sleep $((attempt * 10))
done

echo "-- checking the libraries"
"$repository/Scripts/linux/check-libraries.sh" "$package/Polyvibe"

Xvfb :99 -screen 0 1400x900x24 >/dev/null 2>&1 &
sleep 2

# One launch on data of its own: the window opens, then the prices are kept in the data folder once
# fetched and the request's session ended, and the application is still there.
launch() {
  local data report session step=open
  echo "-- opening Polyvibe, launch $1 of 3"
  data=$(mktemp -d)
  report="$data/report.json"
  cp "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
    "$data/sessions.json"
  DISPLAY=:99 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off \
    POLYVIBE_SHELL_REPORT="$report" dbus-run-session -- \
    bash -c 'echo "$$" >"$1"; exec "$2"' bash "$data/pid" "$package/Polyvibe" >"$log" 2>&1 &
  session=$!
  for _ in $(seq 1 900); do
    if [[ "$step" == open ]] && grep -q '"loaded" *: *true' "$report" 2>/dev/null; then step=fetch; fi
    if [[ "$step" == fetch && -s "$data/Prices/model-prices.json" ]]; then
      sleep 2
      step=stay
      break
    fi
    kill -0 "$session" 2>/dev/null || break
    sleep 0.1
  done
  if ! kill -0 "$session" 2>/dev/null; then
    tail -n 40 "$log"
    echo "FAILED: Polyvibe ended by itself (at: $step)"
    return 1
  fi
  echo "-- stopping Polyvibe, launch $1 of 3"
  # Polyvibe itself: dbus-run-session does not pass the signal on, and ends once Polyvibe has.
  kill "$(cat "$data/pid")"
  for _ in $(seq 1 100); do kill -0 "$session" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$session" 2>/dev/null; then
    tail -n 40 "$log"
    echo "FAILED: still running 10 s after it was asked to stop (at: $step)"
    return 1
  fi
  wait "$session" 2>/dev/null || true
  [[ "$step" == stay ]] && return
  tail -n 40 "$log"
  echo "FAILED: still waiting after 90 s (at: $step)"
  return 1
}

# Three times: what Fedora's curl does to a session let go of does not happen at every launch.
for number in 1 2 3; do launch "$number"; done
echo "OK: the window opens, shows the sessions and fetches the prices, three times"
