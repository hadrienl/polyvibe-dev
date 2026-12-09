#!/bin/bash
# The proof window of #491 on Linux, launched for real: under Xvfb (X11) in light then dark, and
# under a headless Weston (Wayland). Each run measures itself, is screenshotted while it holds its
# window open, and quits on its own. A last run has its accessible tree walked over AT-SPI, as Orca
# would. A run that fails says so in its log; the others go on.
#
# All runs share one session bus with the accessibility bus on it, as on a GNOME desktop.
#
# Usage: interface-proof-linux.sh <Polyvibe executable> <output folder>
set -u

if [[ -z "${PROOF_IN_SESSION:-}" ]]; then
  PROOF_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi

executable=$(realpath "$1")
output=$2
mkdir -p "$output"
output=$(realpath "$output")
script_folder=$(dirname "$(realpath "$0")")
status=0

/usr/libexec/at-spi-bus-launcher --launch-immediately >"$output/at-spi.log" 2>&1 &
sleep 1

# Starts the window with the given environment (`env` arguments), and waits for its measures.
# Sets `pid` and `measures`; returns 1 when no measures came.
launch() {
  local name=$1 hold=$2
  shift 2
  measures="$output/measures-$name.json"
  rm -f "$measures"
  echo "== $name"
  env POLYVIBE_PROOF_MEASURE="$measures" POLYVIBE_PROOF_HOLD="$hold" "$@" "$executable" \
    >"$output/run-$name.log" 2>&1 &
  pid=$!
  # The measures appear once the window has scrolled and resized; then it holds its window open.
  local waited=0
  while [[ ! -f "$measures" ]] && kill -0 "$pid" 2>/dev/null && [[ "$waited" -lt 2400 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ ! -f "$measures" ]]; then
    echo "No measures after $((waited / 10)) s."
    status=1
    return 1
  fi
}

# Waits for the window to quit by itself, then shows its log and measures.
finish() {
  local name=$1
  if kill -0 "$pid" 2>/dev/null && ! timeout 60 tail --pid="$pid" -f /dev/null; then
    echo "Still running a minute after its measures: stopped."
    kill -9 "$pid"
  fi
  wait "$pid"
  local code=$?
  if [[ "$code" -ne 0 ]]; then
    echo "The run of $name failed (exit status $code)."
    status=1
  fi
  grep -v -e '^$' -e 'libEGL warning' "$output/run-$name.log" | tail -n 40
  if [[ -f "$measures" ]]; then cat "$measures" && echo; fi
}

measure() {
  local name=$1 shot=$2
  shift 2
  if launch "$name" 5 "$@"; then
    sleep 1
    $shot "$output/screenshot-$name.png" || echo "No screenshot."
  else
    $shot "$output/screenshot-$name-no-measures.png" || true
  fi
  finish "$name"
}

x11_shot() {
  local file=$1
  import -display :99 -window root "$file"
}
wayland_shot() {
  local file=$1
  (cd "$output" && WAYLAND_DISPLAY=proof-wayland weston-screenshooter >/dev/null 2>&1) &&
    mv "$(ls -t "$output"/wayland-screenshot-*.png | head -n 1)" "$file"
}

# X11: Xvfb at 1600 × 1000 without a window manager; GTK draws its own frame.
Xvfb :99 -screen 0 1600x1000x24 -nolisten tcp &
xvfb=$!
sleep 1
measure x11-light x11_shot DISPLAY=:99 GDK_BACKEND=x11
measure x11-dark x11_shot DISPLAY=:99 GDK_BACKEND=x11 GTK_THEME=Adwaita:dark
# The same window laying all 1,000 messages out, unpaged, as the first proof did: what paging
# saves, the state kept as low as in the paged window.
measure x11-all-messages x11_shot DISPLAY=:99 GDK_BACKEND=x11 POLYVIBE_PROOF_PAGE_SIZE=all
# Layouts laid out again at every update, as before LayoutMemo: what keeping them saves.
measure x11-layouts-not-kept x11_shot DISPLAY=:99 GDK_BACKEND=x11 POLYVIBE_PROOF_LAYOUT_MEMO=off

# What Orca does first: walk the window's accessible tree, then check the window is still alive.
if launch x11-atspi 20 DISPLAY=:99 GDK_BACKEND=x11; then
  python3 "$script_folder/atspi-walk.py" "$pid" >"$output/atspi-walk.json" || echo "The walk failed."
  cat "$output/atspi-walk.json"
  sleep 5
  if kill -0 "$pid" 2>/dev/null; then echo "Alive after the walk."; else echo "Gone after the walk."; fi
fi
finish x11-atspi
kill "$xvfb"

# Wayland: Weston's headless backend, drawn by pixman so that its screenshots hold pixels.
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-$(mktemp -d)}
chmod 700 "$XDG_RUNTIME_DIR"
weston --backend=headless --renderer=pixman --width=1600 --height=1000 --socket=proof-wayland \
  --debug --idle-time=0 >"$output/weston.log" 2>&1 &
weston=$!
sleep 2
measure wayland-light wayland_shot WAYLAND_DISPLAY=proof-wayland GDK_BACKEND=wayland
kill "$weston"

exit "$status"
