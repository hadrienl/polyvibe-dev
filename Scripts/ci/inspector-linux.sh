#!/bin/bash
# The inspector of the real window (#498) under Xvfb, on the sessions a Mac wrote: the session's
# usage, a folder's, the notes under their button, typed in, then in their own window
# (`InspectorProof`). Each step is checked from the report and screenshotted; the notes typed must
# be on disk once the application is closed.
#
# Usage: inspector-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${INSPECTOR_IN_SESSION:-}" ]]; then
  INSPECTOR_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
data=$(mktemp -d)
app= display=
cleanup() {
  for pid in "$app" "$display"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
cp "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  "$data/sessions.json"
export DISPLAY=:97 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export POLYVIBE_INSPECTOR_REPORT="$output/report.json"
rm -f "$POLYVIBE_INSPECTOR_REPORT"
Xvfb :97 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2
"$executable" >"$output/app.log" 2>&1 &
app=$!
for step in bar usage folder notes typed window reattached; do
  matched=0
  for _ in $(seq 1 300); do
    if /usr/bin/python3 - "$POLYVIBE_INSPECTOR_REPORT" "$step" <<'PY' 2>"$output/check.log"
import json, sys
report, step = json.load(open(sys.argv[1])), sys.argv[2]
assert report['step'] == step, f"at {report['step']}, not yet {step}"
assert report['bar'] and report['lines'] > 5, report
assert report['usage'] == (step == 'usage'), report
assert report['folder'] == (step == 'folder'), report
assert report['notes'] == (step in ('notes', 'typed', 'window', 'reattached')), report
assert report['detached'] == (step == 'window'), report
if step in ('typed', 'window', 'reattached'):
    assert report['text'] == 'Polyvibe 👋\nhttps://example.com/498' and report['links'] == 1, report
PY
    then matched=1; break; fi
    kill -0 "$app" || { cat "$output/app.log"; echo "The application ended at $step"; exit 1; }
    sleep 0.1
  done
  import -window root "$output/inspector-$step.png"
  if [[ "$matched" != 1 ]]; then
    cat "$output/check.log" "$output/app.log"
    echo "The inspector did not reach the step $step"
    exit 1
  fi
  echo "OK: $step"
done
# The application quits by itself, right after a last keystroke: the quit must write it.
if ! timeout 30 tail --pid="$app" -f /dev/null; then
  echo "Still running after its quit"
  exit 1
fi
app=
if ! grep -rqF 'last words' "$data" --include='*.txt'; then
  echo "The notes typed are not on disk"
  find "$data" -type f
  exit 1
fi
echo "OK: the notes are on disk"
if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
