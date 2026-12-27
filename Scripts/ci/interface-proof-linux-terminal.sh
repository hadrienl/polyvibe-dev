#!/usr/bin/env bash
# The terminal of the interface proof on Linux (#503): the window opens its Terminal panel, a shell
# runs in it, and the panel is screenshotted under X11 at 100 % and 200 %, light and dark, under
# Weston at 100 % and under sway at Wayland's fractional 125 %; vim and htop are shown; a hundred
# mebibytes are read through it while the main loop's longest pause is measured. Each run writes
# the screen's text with its measures; the checks fail the step.
#
# Usage: interface-proof-linux-terminal.sh <Polyvibe executable> <output folder>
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
export SHELL=/bin/bash
sample="clear; bash $script_folder/terminal-sample.sh; echo POLYVIBE-END-\$(echo OK)"

# Runs the window with its terminal; `shot` takes the screenshot once the measures are written.
run() {
  local name=$1 shot=$2 input=$3 wait=$4
  shift 4
  local measures="$output/$name.json"
  rm -f "$measures"
  echo "== $name"
  env POLYVIBE_PROOF_TERMINAL=1 POLYVIBE_PROOF_TERMINAL_MEASURE="$measures" \
    POLYVIBE_PROOF_TERMINAL_INPUT="$input"$'\n' POLYVIBE_PROOF_TERMINAL_WAIT="$wait" "$@" \
    "$executable" >"$output/$name.log" 2>&1 &
  local pid=$!
  local waited=0
  while [[ ! -f "$measures" ]] && kill -0 "$pid" 2>/dev/null && [[ "$waited" -lt 9000 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  sleep 1
  $shot "$output/$name.png" || echo "No screenshot."
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  grep -v -e '^$' -e 'libEGL warning' "$output/$name.log" | tail -n 20
  if [[ ! -f "$measures" ]]; then
    echo "::error title=Terminal (#503)::$name wrote no measures."
    status=1
    return 1
  fi
}

# Checks a run's measures: `python3` expressions over `m`, the measures, and `screen`, its text.
check() {
  local name=$1
  shift
  python3 - "$output/$name.json" "$name" "$@" <<'PY' || status=1
import json, sys
path, name, *checks = sys.argv[1:]
m = json.load(open(path))
screen = "\n".join(m["screen"])
print({k: v for k, v in m.items() if k != "screen"})
failed = [c for c in checks if not eval(c, {"m": m, "screen": screen})]
for c in failed:
    print(f"::error title=Terminal (#503)::{name}: {c}")
sys.exit(1 if failed else 0)
PY
}

sample_checks=(
  'm["reason"] == "marker"'
  '"|abcd|efgh|ijkl|" in screen'
  '"|漢字|かな|한글|" in screen'
  '"POLYVIBE-END-OK" in screen'
)

x11_shot() {
  local file=$1
  import -display :99 -window root "$file"
}

Xvfb :99 -screen 0 1600x1000x24 -nolisten tcp &
xvfb=$!
sleep 1
run x11-100 x11_shot "$sample" 30 DISPLAY=:99 GDK_BACKEND=x11 &&
  check x11-100 "${sample_checks[@]}" 'm["scale"] == 1' 'm["background"] == "#ffffff"'
run x11-dark x11_shot "$sample" 30 DISPLAY=:99 GDK_BACKEND=x11 GTK_THEME=Adwaita:dark &&
  check x11-dark "${sample_checks[@]}" 'm["background"] == "#1e1e1e"'
# vim and htop print no marker: their screen is taken once it shows the last text checked, which the
# typed command does not hold, rather than after a fixed delay a slow start can outlast.
# From its folder, the file's name short: a message wider than the screen makes vim ask for Enter.
run x11-vim x11_shot "cd $script_folder && vim -u NONE -c 'syntax on' interface-proof-linux-terminal.sh" 60 \
  DISPLAY=:99 GDK_BACKEND=x11 POLYVIBE_PROOF_TERMINAL_END='set -u' &&
  check x11-vim 'm["reason"] == "marker"' '"#!/usr/bin/env bash" in screen' '"set -u" in screen'
run x11-htop x11_shot "htop" 60 DISPLAY=:99 GDK_BACKEND=x11 \
  POLYVIBE_PROOF_TERMINAL_END='PID USER' &&
  check x11-htop 'm["reason"] == "marker"' '"PID USER" in screen'

# The terminal's text over AT-SPI, as Orca reads it (#744): a client listens while the shell
# writes a line a few seconds after the start, then reads the text and the caret's line.
a11y() {
  local name=x11-a11y measures="$output/x11-a11y.json"
  rm -f "$measures"
  echo "== $name"
  env DISPLAY=:99 GDK_BACKEND=x11 POLYVIBE_PROOF_TERMINAL=1 POLYVIBE_PROOF_TERMINAL_MEASURE="$measures" \
    POLYVIBE_PROOF_TERMINAL_INPUT="clear; sleep 6; echo POLYVIBE-A11Y-\$(echo LATE); sleep 2; echo POLYVIBE-END-\$(echo OK)"$'\n' \
    POLYVIBE_PROOF_TERMINAL_WAIT=40 "$executable" >"$output/$name.log" 2>&1 &
  local pid=$!
  python3 "$script_folder/atspi-terminal.py" "$pid" 30 POLYVIBE-A11Y-LATE >"$output/atspi-terminal.json" ||
    echo "The AT-SPI client failed."
  cat "$output/atspi-terminal.json"
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  python3 - "$output/atspi-terminal.json" <<'PY' || status=1
import json, sys
try:
    r = json.load(open(sys.argv[1]))
except Exception as error:  # noqa: BLE001 - the error is the finding
    print(f"::error title=Terminal text (#744)::no result from the AT-SPI client: {error}")
    sys.exit(1)
checks = [
    'r.get("terminalFound")',
    'r.get("textInterface")',
    'r.get("markerInserted")',
    '"POLYVIBE-A11Y-LATE" in "\\n".join(r.get("lastLines", []))',
    'r.get("caretLineStart", -1) <= r.get("caretOffset", -2) <= r.get("caretLineEnd", -3)',
    # The caret where the shell writes: on the text's last line, and told as it moved.
    'r.get("caretLineEnd", -1) >= r.get("characterCount", 0) - 1',
    'r.get("caretMoves", 0) > 0',
]
failed = [c for c in checks if not eval(c, {"r": r})]
for c in failed:
    print(f"::error title=Terminal text (#744)::{c}")
sys.exit(1 if failed else 0)
PY
}
a11y
flood="$output/flood.txt"
python3 "$script_folder/terminal-flood.py" 104857600 >"$flood"
run x11-flood x11_shot "clear; cat $flood; echo POLYVIBE-END-\$(echo OK)" 600 \
  DISPLAY=:99 GDK_BACKEND=x11 &&
  check x11-flood 'm["reason"] == "marker"' 'm["floodBytes"] + m["droppedBytes"] > 0' \
    'm["longestMainLoopGapSeconds"] < 1'
rm -f "$flood"
kill "$xvfb"

Xvfb :99 -screen 0 3200x2000x24 -nolisten tcp &
xvfb=$!
sleep 1
run x11-200 x11_shot "$sample" 30 DISPLAY=:99 GDK_BACKEND=x11 GDK_SCALE=2 &&
  check x11-200 "${sample_checks[@]}" 'm["scale"] == 2'
kill "$xvfb"

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-$(mktemp -d)}
chmod 700 "$XDG_RUNTIME_DIR"

# Weston's headless backend, drawn by pixman so that its screenshots hold pixels.
weston_shot() {
  local file=$1
  (cd "$output" && WAYLAND_DISPLAY=proof-wayland weston-screenshooter >/dev/null 2>&1) &&
    mv "$(ls -t "$output"/wayland-screenshot-*.png | head -n 1)" "$file"
}
# --debug: Weston 13 offers its screenshooter only so.
weston --backend=headless --renderer=pixman --width=1600 --height=1000 --socket=proof-wayland \
  --debug --idle-time=0 >"$output/weston.log" 2>&1 &
weston=$!
sleep 2
run wayland-100 weston_shot "$sample" 30 WAYLAND_DISPLAY=proof-wayland GDK_BACKEND=wayland &&
  check wayland-100 "${sample_checks[@]}"
kill "$weston"

# sway, headless, for Wayland's fractional scale (wp_fractional_scale_v1), which Weston 13 lacks.
cat >"$output/sway.conf" <<'CONF'
output HEADLESS-1 resolution 1600x1000 scale 1.25
default_border none
CONF
WAYLAND_DISPLAY= WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
  sway -c "$output/sway.conf" >"$output/sway.log" 2>&1 &
sway=$!
for _ in $(seq 1 50); do
  socket=$(cd "$XDG_RUNTIME_DIR" && ls wayland-? 2>/dev/null | grep -v proof | head -n 1)
  [[ -n "$socket" ]] && break
  sleep 0.1
done
sway_shot() {
  local file=$1
  WAYLAND_DISPLAY="$socket" grim "$file"
}
run wayland-125 sway_shot "$sample" 30 WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland &&
  check wayland-125 "${sample_checks[@]}" 'm["scale"] == 1.25'
kill "$sway"

exit "$status"
