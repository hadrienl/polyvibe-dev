#!/bin/bash
# The side terminals of the real window (#504) under Xvfb, on the sessions a Mac wrote: a first
# launch opens the session again on a stand-in for its agent, shows the agent's terminal, then a
# panel of it in the conversation; it opens the drawer, types in a shell, opens a second tab, names
# it, is asked before closing it while a command runs, resizes, hides and shows it, drags a tab and
# clicks one twice with the real pointer, drops a file, makes the window narrow and low
# (`TerminalsProof`). A second launch on the same data finds the drawer as it was: its tabs, its
# height, what its shells showed.
#
# Usage: terminals-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${TERMINALS_IN_SESSION:-}" ]]; then
  TERMINALS_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
data=$(mktemp -d)
app= display= tiling= neighbour=
cleanup() {
  for pid in "$neighbour" "$app" "$tiling" "$display"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
mkdir -p "$data/project/.claude/worktrees/feat-488" "$data/home"
# In a folder that is here, with the agent this version knows.
sed -E -e "s#/Users/someone/Projects/polyvibe#$data/project#g" \
  -e 's#("providerID" *: *)"claude"#\1"claude-code"#' \
  "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  >"$data/sessions.json"
export HOME="$data/home" PATH="$repository/Scripts/ci/terminals-agent:$PATH"
export DISPLAY=:96 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export SHELL=/bin/bash
export POLYVIBE_TERMINALS_REPORT="$output/report.json"
Xvfb :96 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2

# The middle of a tab, from the last report, in the pixels of its window.
tab() {
  /usr/bin/python3 -c 'import json, sys
x, y = json.load(open(sys.argv[1]))["tabPoints"][int(sys.argv[2])]
print(round(x) + int(sys.argv[3]), round(y))' "$POLYVIBE_TERMINALS_REPORT" "$1" "${2:-0}"
}

# The real pointer and keys of the steps that wait for them (#820).
use_tabs() {
  local from to
  case "$1" in moved | movedBack | renaming | named) ;; *) return 0 ;; esac
  # Found once, before the pointer is over anything: a tab's tooltip is a window with the same title.
  [[ -n "$window" ]] || window=$(xdotool search --onlyvisible --name '^Polyvibe$' | tail -1)
  case "$1" in
    moved | movedBack)
      read -r -a from < <(tab 0)
      read -r -a to < <(tab 1 20)
      xdotool mousemove --window "$window" "${from[@]}" mousedown 1
      for part in 1 2 3 4; do
        sleep 0.1
        xdotool mousemove --window "$window" $((from[0] + (to[0] - from[0]) * part / 4)) "${to[1]}"
      done
      sleep 0.3
      import -window root "$output/terminals-$1-dragging.png"
      xdotool mouseup 1
      ;;
    renaming)
      read -r -a to < <(tab 1)
      xdotool mousemove --window "$window" "${to[@]}" click --repeat 2 --delay 120 1
      ;;
    named)
      xdotool windowfocus "$window" key ctrl+a type Tests
      xdotool key Return ;;
  esac
}

# run <phase> <step>…
run() {
  local phase=$1
  shift
  rm -f "$POLYVIBE_TERMINALS_REPORT"
  POLYVIBE_TERMINALS_PHASE=$phase "$executable" >"$output/app-$phase.log" 2>&1 &
  app=$!
  window=
  local step matched
  for step in "$@"; do
    matched=0
    use_tabs "$step"
    for _ in $(seq 1 900); do
      if /usr/bin/python3 - "$POLYVIBE_TERMINALS_REPORT" "$step" "$output" <<'PY' 2>"$output/check.log"
import json, sys
report, step = json.load(open(sys.argv[1])), sys.argv[2]
assert report['step'] == step, f"at {report['step']}, not yet {step}"
assert report['done'], report
# Kept: a step refused is followed by the next, whose report takes its place.
json.dump(report, open(f"{sys.argv[3]}/report-{step}.json", "w"))
# On one line, and wholly in the window (#857).
assert 0 < report['barHeight'] < 60 and abs(report['barUnder']) < 1, report
assert 0 < report['barNeeds'] <= report['barOffered'], report
if step == 'fits':
    sys.exit()
agent = step in ('agent', 'terminal', 'block', 'blockClosed')
assert report['agentTerminal'] == (step == 'terminal'), report
assert (report['block'] == '/model') == (step == 'block'), report
if agent:
    assert 'PROOF-AGENT' in report['agentText'], report
    assert report['agentGrid'][0] > 40, report
    sys.exit()
assert report['drawer'] == (step != 'hidden'), report
second = step not in ('opened', 'typed')
assert len(report['tabs']) == (3 if step == 'third' else 2 if second else 1), report
if second and step != 'second':
    renamed = step in ('named', 'front', 'dropped', 'narrow', 'wide', 'restored')
    assert report['tabs'][0 if step == 'moved' else 1] == ('Tests' if renamed else 'Build'), report
assert report['renaming'] == (step == 'renaming'), report
assert bool(report['asks']) == (step == 'asked'), report
if step in ('typed', 'switched', 'shown', 'web', 'session', 'back', 'front', 'wide', 'restored'):
    assert 'POLYVIBE-42' in report['text'], report
if step in ('resized', 'switched', 'shown', 'web', 'session', 'back', 'moved', 'movedBack', 'renaming',
            'front', 'dropped', 'wide', 'restored'):
    assert abs(report['height'] - 300) < 1, report
if step != 'hidden':
    assert report['grid'][0] > 40 and report['grid'][1] >= 3, report
PY
      then matched=1; break; fi
      kill -0 "$app" 2>/dev/null \
        || { cat "$output/app-$phase.log" "$output/report-$step.json"; echo "The application ended at $step"; exit 1; }
      sleep 0.1
    done
    import -window root "$output/terminals-$step.png"
    if [[ "$matched" != 1 ]]; then
      cat "$output/check.log" "$output/app-$phase.log"
      echo "The terminals did not reach the step $step"
      exit 1
    fi
    echo "OK: $step"
  done
  if ! timeout 30 tail --pid="$app" -f /dev/null; then
    echo "Still running after its quit"
    exit 1
  fi
  app=
  if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app-$phase.log"; then
    echo "GTK complained: see above"
    exit 1
  fi
}

run first fits agent terminal block blockClosed opened typed second renamed running asked kept resized switched hidden shown \
  web session \
  third closed back moved movedBack renaming named front dropped narrow wide
run restored fits restored
echo "OK: the drawer came back after a restart"

# Launches the window on its session, at the size given from outside. Sets `app` and `window`.
open_sized() {
  local phase=$1 matched
  export POLYVIBE_TERMINALS_REPORT="$output/report-$phase.json"
  rm -f "$POLYVIBE_TERMINALS_REPORT"
  POLYVIBE_TERMINALS_PHASE=$phase "$executable" >"$output/app-$phase.log" 2>&1 &
  app=$!
  matched=0
  for _ in $(seq 1 600); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(not (r["step"] == "sized" and r["done"]))' "$POLYVIBE_TERMINALS_REPORT" 2>/dev/null; then
      matched=1
      break
    fi
    sleep 0.1
  done
  [[ "$matched" == 1 ]] || { cat "$output/app-$phase.log"; echo "No session opened ($phase)"; exit 1; }
  window=$(xdotool search --onlyvisible --name '^Polyvibe$' | tail -1)
}

# Sets `used`, the processor's share over two seconds, and `width` and `height`, the window's.
measure() {
  local start end
  start=$(cut -d ' ' -f 14,15 "/proc/$app/stat" | tr ' ' '+')
  sleep 2
  end=$(cut -d ' ' -f 14,15 "/proc/$app/stat" | tr ' ' '+')
  used=$(((($end) - ($start)) * 100 / $(getconf CLK_TCK) / 2))
  read -r width height < <(xdotool getwindowgeometry "$window" \
    | sed -nE 's/.*Geometry: ([0-9]+)x([0-9]+).*/\1 \2/p')
}

close_sized() {
  kill "$app"
  wait "$app" 2>/dev/null || true
  app=
  if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL|GtkCustomRootWidget' "$output/app-$1.log"; then
    echo "GTK complained: see above"
    exit 1
  fi
}

# The window made narrow (#848), its drawer shown and hidden: it is left neither lower than asked nor
# narrower than its content, by the least size GTK gives the window, and the processor settles. It
# fell to its title bar, a processor busy, under what its content needs and a little above. Twice in
# a row under it: GTK does not ask twice for the size it needs.
for phase in sized sizedWithoutDrawer; do
  open_sized "$phase"
  for size in "1100 760" "1010 760" "880 760" "840 600" "1300 760" "1100 760"; do
    read -r asked_width asked_height <<<"$size"
    xdotool windowsize "$window" "$asked_width" "$asked_height"
    sleep 3
    measure
    least=$(xprop -id "$window" WM_NORMAL_HINTS \
      | sed -nE 's/.*minimum size: ([0-9]+) by.*/\1/p')
    import -window root "$output/terminals-$phase-$asked_width.png"
    echo "$phase, ${asked_width}x$asked_height asked: ${width}x$height, at least $least wide," \
      "$used % of a processor"
    [[ "$width" -ge "$asked_width" && "$width" -le 1300 && "$width" -ge "${least:-9999}" ]] \
      || { echo "The window did not keep its width"; exit 1; }
    # Its content needs more than the two narrowest: a lower least size would let it be cut unseen. No
    # more than the bar under the session at its narrowest (#857), 1007 since #881, and the dot of 13
    # points its terminals' button takes when one that is hidden prints.
    [[ "$asked_width" -gt 880 || ( "$least" -gt "$asked_width" && "$least" -lt 1036 ) ]] \
      || { echo "The least size is not the content's"; exit 1; }
    [[ "$height" -ge "$asked_height" && "$height" -le $((asked_height + 60)) ]] \
      || { echo "The window did not keep its height"; exit 1; }
    [[ "$used" -lt 30 ]] || { echo "The processor does not settle"; exit 1; }
    # On one line, and wholly in the window (#857).
    /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
narrow = int(sys.argv[2]) <= 1010
print("  bar", r["barHeight"], "high,", r["barUnder"], "above the bottom, step", r["barStep"],
      "needs", r["barNeeds"], "of", r["barOffered"])
sys.exit(not (r["step"] == "held" and 0 < r["barHeight"] < 60 and abs(r["barUnder"]) < 1
              and 0 < r["barNeeds"] <= r["barOffered"] and (r["barStep"] > 0 or not narrow)))' \
      "$POLYVIBE_TERMINALS_REPORT" "$asked_width" || { echo "The bar folds, is cut, or leaves the window"; exit 1; }
  done
  close_sized "$phase"
done
echo "OK: a narrow window keeps its height"

# Held by a tiling window manager at half the screen, less than its content needs (#848): the
# processor settles, and the window is whole again once it has the screen.
printf '# i3 config file (v4)\nfont pango:monospace 8\ndefault_border none\n' >"$output/i3.conf"
i3 -c "$output/i3.conf" >"$output/i3.log" 2>&1 &
tiling=$!
sleep 1
open_sized sizedWithoutDrawer
xterm &
neighbour=$!
# The session opened a few seconds ago, and its web view with it: they settle too.
for _ in $(seq 1 10); do
  sleep 1
  measure
  echo "tiled: ${width}x$height, $used % of a processor"
  [[ "$used" -ge 30 ]] || break
done
import -window root "$output/terminals-tiled.png"
[[ "$width" -le 720 ]] || { echo "The window is not held"; exit 1; }
[[ "$used" -lt 30 ]] || { echo "The processor does not settle"; exit 1; }
kill "$neighbour"
wait "$neighbour" 2>/dev/null || true
neighbour=
sleep 3
measure
import -window root "$output/terminals-tiled-alone.png"
echo "alone: ${width}x$height, $used % of a processor"
[[ "$width" -ge 1390 && "$used" -lt 30 ]] || { echo "The window did not come back"; exit 1; }
close_sized sizedWithoutDrawer
echo "OK: a window held narrow settles"
