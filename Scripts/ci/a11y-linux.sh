#!/bin/bash
# What Orca is given of Polyvibe's screens and where Tab goes (#500): the real window under Xvfb and
# a window manager, walked over AT-SPI by a11y-linux.py, judged by a11y-check.py.
#
# With A11Y_CONTRAST=1, under GNOME's high contrast theme and with its text half as large again.
#
# With A11Y_LANGUAGE=<language>, in that language: A11Y_CATALOGS is the folder of the compiled
# catalogs, and a text left in English is a problem. A11Y_DISPLAY lets several run at once.
#
# With A11Y_FIELDS=1, instead of the screens: what the fields do of what is typed in them (#887,
# fields_linux.py).
#
# With A11Y_CHILDREN=1, instead of the screens: a coordinator's children folded and unfolded (#914,
# children_linux.py).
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
  # The application writes its report until it ends: given two seconds to.
  sleep 2
  for pid in "${pids[@]}"; do kill -9 "$pid" 2>/dev/null || true; done
  rm -rf "$data" || true
}
trap cleanup EXIT
export A11Y_PROJECT="$data/My project"
mkdir "$A11Y_PROJECT"
/usr/bin/python3 "$scripts/creation-sessions.py" 4 2 \
  <"$scripts/../../Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  >"$data/sessions.json"
export DISPLAY=":${A11Y_DISPLAY:-94}" GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_BEHAVIOUR=--hold GTK_A11Y=atspi
export POLYVIBE_CREATION_REPORT="$data/report.json"
if [[ -n "${A11Y_LANGUAGE:-}" ]]; then export LANGUAGE="$A11Y_LANGUAGE" LC_ALL=C.UTF-8; fi
if [[ "${A11Y_CONTRAST:-}" == 1 ]]; then
  # What GTK is told by GNOME's settings: its theme, and 144 dots per inch for text in place of 96,
  # which X11 gives itself (below).
  export XDG_CONFIG_HOME="$data/config"
  mkdir -p "$XDG_CONFIG_HOME/gtk-4.0"
  printf '[Settings]\ngtk-theme-name=HighContrast\n' \
    >"$XDG_CONFIG_HOME/gtk-4.0/settings.ini"
fi
Xvfb "$DISPLAY" -screen 0 1500x1000x24 -noreset >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
if [[ "${A11Y_CONTRAST:-}" == 1 ]]; then
  xprop -root -f RESOURCE_MANAGER 8s -set RESOURCE_MANAGER $'Xft.dpi:\t144\n'
fi
metacity --display="$DISPLAY" >"$output/metacity.log" 2>&1 &
pids+=($!)
/usr/libexec/at-spi-bus-launcher --launch-immediately >"$output/at-spi.log" 2>&1 &
pids+=($!)
sleep 1
# The bus Orca listens to, heard from outside: what the application announces.
address=$(dbus-send --session --print-reply=literal --dest=org.a11y.Bus /org/a11y/bus \
  org.a11y.Bus.GetAddress | tr -d ' \n')
dbus-monitor --address "$address" "member='Announcement'" >"$output/announcements.log" 2>&1 &
pids+=($!)
"$executable" >"$output/app.log" 2>&1 &
app=$!
pids+=("$app")
if ! /usr/bin/python3 "$scripts/a11y-linux.py" "$app" "$output"; then
  tail -50 "$output/app.log"
  exit 1
fi
kill -0 "$app" || { echo "The application ended"; exit 1; }
if [[ -n "${A11Y_CHILDREN:-}" ]] && grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
if [[ -n "${A11Y_FIELDS:-}${A11Y_CHILDREN:-}" ]]; then exit 0; fi
/usr/bin/python3 "$scripts/a11y-check.py" "$output" "${@:3}"
