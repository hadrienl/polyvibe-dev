#!/bin/bash
# The real settings window, with a deterministic portal on an isolated bus: initial light,
# then dark and light again in the same process, with screenshots and environment reports.
set -euo pipefail
if [[ -z "${SETTINGS_IN_SESSION:-}" ]]; then
  SETTINGS_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
data=$(mktemp -d)
app= portal= display=
cleanup() {
  for pid in "$app" "$portal" "$display"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
export DISPLAY=:98 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export POLYVIBE_SETTINGS_REPORT="$output/report.json"
echo light > "$output/mode"
/usr/bin/python3 "$repository/Scripts/ci/settings-portal.py" "$output/mode" >"$output/portal.log" 2>&1 &
portal=$!
Xvfb :98 -screen 0 1600x1000x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2
"$executable" >"$output/app.log" 2>&1 &
app=$!
for mode in light dark light; do
  echo "$mode" > "$output/mode"
  matched=0
  for _ in $(seq 1 300); do
    if /usr/bin/python3 - "$POLYVIBE_SETTINGS_REPORT" "$mode" <<'PY' 2>/dev/null
import json, sys
report = json.load(open(sys.argv[1]))
assert report['dark'] == (sys.argv[2] == 'dark')
assert report['page'] == 'general'
assert 'confirm-stopping' in report['rows']
assert {'general', 'conversation', 'sessionAppearance', 'coordination', 'worktrees', 'privacy'} <= set(report['pages'])
PY
    then matched=1; break; fi
    kill -0 "$app"
    sleep 0.2
  done
  if [[ "$matched" != 1 ]]; then cat "$output/app.log"; echo "Appearance did not become $mode"; exit 1; fi
  sleep 2
  cp "$POLYVIBE_SETTINGS_REPORT" "$output/report-$mode.json"
  import -window root "$output/settings-$mode.png"
  echo "OK: settings window in $mode mode, process $app"
done

# A theme that is gone, whose name has 120 characters, on the page that shows it in a menu (#828):
# a page wider than its window made SwiftCrossUI and GTK resize it in turn without end. The window
# keeps its size and the processor settles, at the window's usual size, then in a narrow one.
kill "$app" && wait "$app" 2>/dev/null || true
unset POLYVIBE_SETTINGS_REPORT
export POLYVIBE_CREATION_REPORT="$output/wide-page.json"
rm -f "$POLYVIBE_CREATION_REPORT"
"$executable" >"$output/app-wide-page.log" 2>&1 &
app=$!
fail() {
  import -window root "$output/settings-wide-page-failed.png"
  tail -20 "$output/app-wide-page.log"
  echo "FAILED: $1"
  exit 1
}
expect() {
  for _ in $(seq 1 150); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_CREATION_REPORT" "$1" 2>/dev/null; then return; fi
    sleep 0.2
  done
  fail "$1"
}
ask() {
  printf '%s\n' "$1" >"$POLYVIBE_CREATION_REPORT.part"
  mv "$POLYVIBE_CREATION_REPORT.part" "$POLYVIBE_CREATION_REPORT.command"
}
# settles <name> <least width> <most width> <least height>: the settings window keeps a size within
# these, and the application's share of a processor over four seconds is small.
settles() {
  sleep 3
  local before after start used width height
  before=$(xdotool getwindowgeometry "$window" | grep Geometry)
  start=$(cut -d ' ' -f 14,15 "/proc/$app/stat" | tr ' ' '+')
  sleep 4
  used=$((($(cut -d ' ' -f 14,15 "/proc/$app/stat" | tr ' ' '+') - ($start)) * 100 / $(getconf CLK_TCK) / 4))
  after=$(xdotool getwindowgeometry "$window" | grep Geometry)
  import -window root "$output/settings-wide-page-$1.png"
  echo "$1: $before, then $after, $used % of a processor"
  [[ "$before" == "$after" ]] || fail "the window changed size by itself ($1)"
  read -r width height < <(sed -E 's/.*: ([0-9]+)x([0-9]+).*/\1 \2/' <<<"$after")
  [[ "$width" -ge "$2" && "$width" -le "$3" && "$height" -ge "$4" ]] \
    || fail "the window is $width x $height ($1)"
  [[ "$used" -lt 30 ]] || fail "the processor does not settle ($1): $used %"
}
name=$(printf 'Solarized%.0s' $(seq 1 14))
expect "r['stage'] == 'none'"
ask "theme $name"
expect "r['theme'] == '$name'"
ask "page conversation"
expect "r['settings'] == 'conversation'"
window=
for _ in $(seq 1 50); do
  window=$(xdotool search --onlyvisible --name '^Settings$' | tail -1 || true)
  [[ -z "$window" ]] || break
  sleep 0.2
done
[[ -n "$window" ]] || fail "no settings window"
settles usual 900 1100 600
xdotool windowsize "$window" 560 500
settles narrow 400 700 400
# Under the least width of its content, twice: it takes it back each time (#848).
for width in 150 170; do
  xdotool windowsize "$window" "$width" 500
  sleep 1
  least=$(xprop -id "$window" WM_NORMAL_HINTS | sed -nE 's/.*minimum size: ([0-9]+) by.*/\1/p')
  [[ "${least:-0}" -gt "$width" ]] || fail "no least width above $width: ${least:-none}"
  settles "least-$width" "$least" 700 400
done
kill -0 "$app" || fail "the application ended"
echo "OK: a name of ${#name} characters leaves the settings window as it is"
