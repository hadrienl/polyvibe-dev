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
