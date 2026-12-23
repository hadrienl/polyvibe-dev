#!/bin/bash
# What Orca is given of Polyvibe's screens and where Tab goes (#500): the real window under Xvfb and
# a window manager, walked over AT-SPI by a11y-linux.py, judged by a11y-check.py.
#
# Usage: a11y-linux.sh <Polyvibe executable> <output folder> [--report-only]
set -euo pipefail
if [[ -z "${A11Y_IN_SESSION:-}" ]]; then
  A11Y_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
scripts=$(realpath "$(dirname "$0")")
data=$(mktemp -d)
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
export A11Y_PROJECT="$data/My project"
mkdir "$A11Y_PROJECT"
/usr/bin/python3 "$scripts/creation-sessions.py" 4 \
  <"$scripts/../../Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  >"$data/sessions.json"
export DISPLAY=:94 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_BEHAVIOUR=--hold GTK_A11Y=atspi
export POLYVIBE_CREATION_REPORT="$data/report.json"
Xvfb :94 -screen 0 1500x1000x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:94 >"$output/metacity.log" 2>&1 &
pids+=($!)
/usr/libexec/at-spi-bus-launcher --launch-immediately >"$output/at-spi.log" 2>&1 &
pids+=($!)
sleep 1
"$executable" >"$output/app.log" 2>&1 &
app=$!
pids+=("$app")
if ! /usr/bin/python3 "$scripts/a11y-linux.py" "$app" "$output"; then
  tail -50 "$output/app.log"
  exit 1
fi
kill -0 "$app" || { echo "The application ended"; exit 1; }
/usr/bin/python3 "$scripts/a11y-check.py" "$output" "${@:3}"
