#!/bin/bash
# The conversation view on Linux (#495), under a headless sway (Wayland): the window shows a
# made-up conversation of 2,000 messages (`ConversationSample`) in its GtkTextView, writes how long
# its page took (`POLYVIBE_CONVERSATION_REPORT`), and is screenshotted. Its checks fail the job.
#
# Usage: conversation-linux.sh <Polyvibe executable> <output folder>
set -u

if [[ -z "${CONVERSATION_IN_SESSION:-}" ]]; then
  CONVERSATION_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi

executable=$(realpath "$1")
output=$2
mkdir -p "$output"
output=$(realpath "$output")
status=0
data=$(mktemp -d)
report="$output/report.json"

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-$(mktemp -d)}
chmod 700 "$XDG_RUNTIME_DIR"
cat >"$output/sway.conf" <<'CONF'
output HEADLESS-1 resolution 1400x1000 scale 1
default_border none
for_window [title="Polyvibe"] floating enable, resize set width 1200 px height 900 px, move position 0 0
CONF
WAYLAND_DISPLAY= WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
  sway -c "$output/sway.conf" >"$output/sway.log" 2>&1 &
sway=$!
for _ in $(seq 1 50); do
  socket=$(cd "$XDG_RUNTIME_DIR" && ls wayland-? 2>/dev/null | head -n 1)
  ipc=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -n 1)
  [[ -n "$socket" && -n "$ipc" ]] && break
  sleep 0.1
done

# The composer's native clipboard path (#496), including restoration without a paste event.
# Built by the clang of the Swift toolchain: its image has no `cc`.
composer_source=App/VibeManagerWindows/Sources/CConversationText
if ! "${CC:-clang}" Scripts/ci/composer-gtk.c "$composer_source/composer.c" "$composer_source/composer_state.c" -I"$composer_source/include" \
  $(pkg-config --cflags --libs gtk4) -o "$data/composer-gtk" ||
  ! WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland timeout 20 "$data/composer-gtk"; then
  status=1
fi

env VIBE_DATA_DIRECTORY="$data" POLYVIBE_CONVERSATION_REPORT="$report" \
  POLYVIBE_CONVERSATION_MESSAGES=2000 WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland \
  "$executable" >"$output/run.log" 2>&1 &
pid=$!
waited=0
until [[ -s "$report" ]]; do
  if ! kill -0 "$pid" 2>/dev/null || [[ "$waited" -ge 1200 ]]; then
    echo "No report after $((waited / 10)) s."
    tail -n 40 "$output/run.log"
    status=1
    break
  fi
  sleep 0.1
  waited=$((waited + 1))
done
sleep 3
WAYLAND_DISPLAY="$socket" grim "$output/screenshot.png" || echo "No screenshot."
command swaymsg -s "$ipc" '[title="Polyvibe"] kill' >/dev/null
timeout 30 tail --pid="$pid" -f /dev/null || kill -9 "$pid"
grep -v -e '^$' -e 'libEGL warning' "$output/run.log" | tail -n 20

if [[ -s "$report" ]]; then
  cat "$report" && echo
  python3 - "$report" <<'PY' || status=1
import json, sys
report = json.load(open(sys.argv[1]))
checks = [
    ("2,000 messages read into the model", report["messages"] == 2000 and report["blocks"] > 1000),
    ("its last page written: 60 blocks and the line over them", report["shownBlocks"] == 61),
    ("opened in under two seconds: read, written and drawn",
     report["readMilliseconds"] + report["writtenMilliseconds"] + report["idleMilliseconds"] < 2000),
    ("a page of earlier messages added above", report["shownAfterEarlier"] == 121),
]
failed = False
for description, holds in checks:
    print(("OK: " if holds else "FAILED: ") + description)
    failed = failed or not holds
sys.exit(1 if failed else 0)
PY
fi

kill "$sway"
rm -rf "$data"
exit "$status"
