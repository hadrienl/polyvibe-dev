#!/bin/bash
# The proof window of #491 on Linux, launched for real: once under Xvfb (X11) and once under a
# headless Weston (Wayland), in light then dark. Each run measures itself, is screenshotted while it
# holds its window open, and quits on its own. A run that fails says so in its log; the others go on.
#
# Usage: interface-proof-linux.sh <Polyvibe executable> <output folder>
set -u

executable=$1
output=$2
mkdir -p "$output"
status=0

# Runs one measure: $1 its name, then the command that wraps the window (a display server).
measure() {
  local name=$1
  shift
  local measures="$output/measures-$name.json"
  local log="$output/run-$name.log"
  rm -f "$measures"
  echo "== $name"
  POLYVIBE_PROOF_MEASURE="$measures" POLYVIBE_PROOF_HOLD=5 "$@" >"$log" 2>&1 &
  local pid=$!
  # The measures appear once the window has scrolled and resized; then it holds for the screenshot.
  local waited=0
  while [ ! -f "$measures" ] && kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 3000 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if [ -f "$measures" ]; then
    sleep 1
    screenshot "$name"
  else
    echo "No measures after $((waited / 10)) s."
  fi
  if ! wait "$pid"; then
    echo "The run of $name failed; its log:"
    status=1
  fi
  tail -n 40 "$log"
  [ -f "$measures" ] && cat "$measures"
}

# The screenshot of whichever display the current run draws on.
screenshot() {
  if [ -n "${PROOF_WAYLAND_SOCKET:-}" ]; then
    WAYLAND_DISPLAY=$PROOF_WAYLAND_SOCKET weston-screenshooter >/dev/null 2>&1 &&
      mv "$(ls -t wayland-screenshot-*.png | head -n 1)" "$output/screenshot-$1.png"
  else
    import -display "$PROOF_X_DISPLAY" -window root "$output/screenshot-$1.png"
  fi
}

# X11: Xvfb at 1600 × 1000, a session bus for GTK, no window manager (GTK draws its own frame).
Xvfb :99 -screen 0 1600x1000x24 -nolisten tcp &
xvfb=$!
sleep 1
export PROOF_X_DISPLAY=:99
measure x11-light env DISPLAY=:99 GDK_BACKEND=x11 dbus-run-session "$executable"
measure x11-dark env DISPLAY=:99 GDK_BACKEND=x11 GTK_THEME=Adwaita:dark dbus-run-session "$executable"
kill "$xvfb"
unset PROOF_X_DISPLAY

# Wayland: Weston's headless backend, drawn by pixman so that its screenshots hold pixels.
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-$(mktemp -d)}
chmod 700 "$XDG_RUNTIME_DIR"
weston --backend=headless --renderer=pixman --width=1600 --height=1000 --socket=proof-wayland \
  --debug --idle-time=0 >"$output/weston.log" 2>&1 &
weston=$!
sleep 2
export PROOF_WAYLAND_SOCKET=proof-wayland
measure wayland-light env WAYLAND_DISPLAY=proof-wayland GDK_BACKEND=wayland dbus-run-session "$executable"
kill "$weston"

exit "$status"
