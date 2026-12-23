#!/bin/bash
# The page of the avatars in the real settings window (#510), under Xvfb: the archive of an avatar
# made on a Mac is imported, kept, put in use, then exported and read again from outside. The state
# is read from `AvatarsProof`'s report, which also answers in the place of the system's file dialogs.
#
# Usage: avatars-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${AVATARS_IN_SESSION:-}" ]]; then
  AVATARS_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
archive="$repository/Packages/VibeManagerKit/Sources/VibeAvatar/Resources/DefaultAvatar.zip"
data=$(mktemp -d)
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
export DISPLAY=:94 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
# The settings open by themselves with their report.
export POLYVIBE_SETTINGS_REPORT="$output/settings.json" POLYVIBE_AVATARS_REPORT="$output/report.json"
rm -f "$POLYVIBE_AVATARS_REPORT" "$output/exported.zip"
Xvfb :94 -screen 0 1600x1000x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
"$executable" >"$output/app.log" 2>&1 &
app=$!
pids+=("$app")

fail() {
  import -window root "$output/avatars-failed.png"
  cat "$POLYVIBE_AVATARS_REPORT" "$output/app.log"
  echo "FAILED: $1"
  exit 1
}
# Waits for the report to say `$2`, a Python expression over `r`, sixty seconds at most.
expect() {
  for _ in $(seq 1 600); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_AVATARS_REPORT" "$2" 2>/dev/null; then
      echo "OK: $1"
      return
    fi
    kill -0 "$app" 2>/dev/null || fail "the application ended ($1)"
    sleep 0.1
  done
  fail "$1"
}
ask() {
  echo "$1" >"$POLYVIBE_AVATARS_REPORT.part"
  mv "$POLYVIBE_AVATARS_REPORT.part" "$POLYVIBE_AVATARS_REPORT.command"
}

expect "the default avatar is read" "len(r['rows']) == 1 and r['inUse'] == 'default'"
ask "open avatars"
expect "the page shows it, its ten expressions with it" \
  "r['page'] == 'avatars' and r['pictures'] == 1 and r['tiles'] == 10"
expect "its preview moves" \
  "len(r['expressions']) >= 3 and any(x.startswith('mouth') for x in r['expressions'])"
sleep 1
import -window root "$output/avatars-default.png"
ask "import $archive"
expect "the archive of a Mac is imported, to check" \
  "len(r['rows']) == 2 and r['isDraft'] and r['tiles'] == 10 and not r['notes']"
sleep 1
import -window root "$output/avatars-draft.png"
ask "keep selected"
expect "kept, it is the avatar of the panel" "not r['isDraft'] and r['inUse'] != 'default'"
ask "export $output/exported.zip"
for _ in $(seq 1 100); do [[ -s "$output/exported.zip" ]] && break; sleep 0.1; done
/usr/bin/python3 -I - "$output/exported.zip" <<'PY' || fail "the archive exported is not whole"
import sys, zipfile
archive = zipfile.ZipFile(sys.argv[1])
assert archive.testzip() is None
images = [n for n in archive.namelist() if n.endswith(".png") and archive.read(n)[:4] == b"\x89PNG"]
assert len(images) >= 10, archive.namelist()
print("OK: exported,", ", ".join(archive.namelist()))
PY
sleep 1
import -window root "$output/avatars-kept.png"
if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
