#!/bin/bash
# What the sidebar and the shell added (#493, #494), in the real window under Xvfb, on the sessions
# a Mac wrote: a stopped session's composer, the question before quitting, a session's icon and
# theme, the automatic archive's page, a question of the settings left by Escape (`ParityProof`). Each step is checked from the report and
# screenshotted; the application then quits by its menu's command.
#
# Usage: parity-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${PARITY_IN_SESSION:-}" ]]; then
  PARITY_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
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
export DISPLAY=:96 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export POLYVIBE_PARITY_REPORT="$output/report.json"
rm -f "$POLYVIBE_PARITY_REPORT"
Xvfb :96 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2
"$executable" >"$output/app.log" 2>&1 &
app=$!
for step in stopped question cancelled icon theme archive confirm kept; do
  matched=0
  for _ in $(seq 1 300); do
    if /usr/bin/python3 - "$POLYVIBE_PARITY_REPORT" "$step" <<'PY' 2>"$output/check.log"
import json, sys
report, step = json.load(open(sys.argv[1])), sys.argv[2]
assert report['step'] == step, f"at {report['step']}, not yet {step}"
assert report['shown'] and report['placeholder'] and not report['editable'], report
assert report['question'] == (step == 'question'), report
assert report['answer'] == (-1 if step in ('stopped', 'question') else 2), report
assert report['stages'] == {'icon': ['appearance'], 'theme': ['theme']}.get(step, []), report
assert report['settingsQuestion'] == (step == 'confirm'), report
assert report['settingsAnswer'] == (1 if step == 'kept' else -1), report
if step == 'archive':
    assert report['page'] == 'archiveRules', report
    assert report['sections'] == ['head', 'rules', 'protections', 'notice'], report
PY
    then matched=1; break; fi
    kill -0 "$app" || { cat "$output/check.log"; cat "$output/app.log"; echo "The application ended at $step"; exit 1; }
    sleep 0.1
  done
  import -window root "$output/parity-$step.png"
  if [[ "$matched" != 1 ]]; then
    cat "$output/check.log" "$output/app.log"
    echo "The window did not reach the step $step"
    exit 1
  fi
  echo "OK: $step"
done
if ! timeout 30 tail --pid="$app" -f /dev/null; then
  echo "Still running after Quit"
  exit 1
fi
wait "$app" || { code=$?; app=; cat "$output/app.log"; echo "Quit ended with the status $code"; exit 1; }
app=
echo "OK: quit"
if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
