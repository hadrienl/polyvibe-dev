#!/bin/bash
# The time a letter takes to show in the composer (#890): real keys under Xvfb, timed to their pixels,
# in a session just created whose conversation is empty, then in a long one, with a short text and a
# long one, the agent at rest then writing.
#
# With LATENCY_LIMIT=<milliseconds>, fails over it. With LATENCY_PROFILE=1, `perf` says where the time
# goes, in <output folder>/profile-*.txt. LATENCY_EXCHANGES: the lengths of the conversations.
#
# Usage: latency-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${LATENCY_IN_SESSION:-}" ]]; then
  LATENCY_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
scripts=$(realpath "$(dirname "$0")")
work=$(mktemp -d)
app= writer= pids=()
cleanup() {
  for pid in "$app" "$writer" "${pids[@]}"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT
export DISPLAY=:92 GDK_BACKEND=x11 VIBE_TERMINAL_HOST=off VIBE_ENABLE_MOCK_AGENT=only
export VIBE_MOCK_BEHAVIOUR="--hold --session-id mock-latency"
# A caret that blinks would pass for a letter.
export XDG_CONFIG_HOME="$work/config"
mkdir -p "$XDG_CONFIG_HOME/gtk-4.0" "$work/project"
printf '[Settings]\ngtk-cursor-blink=false\n' >"$XDG_CONFIG_HOME/gtk-4.0/settings.ini"
Xvfb "$DISPLAY" -screen 0 1400x900x24 -noreset >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display="$DISPLAY" >"$output/metacity.log" 2>&1 &
pids+=($!)
export LATENCY_MEASURES="$output/latency-linux.json"
rm -f "$LATENCY_MEASURES"

expect() {
  for _ in $(seq 1 300); do
    if /usr/bin/python3 -c 'import json, sys
def typed_alone(text, measures):
    text = text.replace("A long request, with what was tried and what is expected of the change. ", "")
    text = text.replace("\n", "")
    for _ in range(measures):
        if "thequickbrownfoxjump" * 2 not in text: return None
        text = text.replace("thequickbrownfoxjump" * 2, "", 1)
    return text
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_CREATION_REPORT" "$1" 2>/dev/null; then return; fi
    kill -0 "$app" 2>/dev/null || break
    sleep 0.2
  done
  import -window root "$output/latency-failed.png" || true
  tail -40 "$output/app.log"
  echo "FAILED: $1"
  exit 1
}
ask() {
  printf '%s\n' "$1" >"$POLYVIBE_CREATION_REPORT.part"
  mv "$POLYVIBE_CREATION_REPORT.part" "$POLYVIBE_CREATION_REPORT.command"
}
# measure <name> <file name> [--fill]
measure() {
  local recorder=
  # A real click in the text, in the lower part of the window, centered on the screen.
  xdotool mousemove 850 655 click 1
  sleep 1
  if [[ -n "${LATENCY_PROFILE:-}" ]]; then
    perf record -q -F 499 -g -p "$app" -o "$work/perf.data" >/dev/null 2>&1 &
    recorder=$!
  fi
  /usr/bin/python3 "$scripts/latency_linux.py" "$app" "$1" "${@:3}"
  import -window root "$output/latency-$2.png"
  # Seen late or not, none is lost: without the forty letters of each measure so far, wherever the
  # caret was, and the long text pasted, there are only the two that found the line.
  typed=$((typed + 1))
  expect "typed_alone(r['composerText'], $typed) == 'ab'"
  echo "OK: $1, every letter typed is in the text"
  if [[ -n "$recorder" ]]; then
    kill -INT "$recorder" && wait "$recorder" || true
    perf report -i "$work/perf.data" --children --no-demangle -g none --percent-limit 1 --stdio \
      2>/dev/null | swift demangle --simplified >"$output/profile-$2.txt" || true
  fi
}
for exchanges in ${LATENCY_EXCHANGES:-0 300}; do
  export VIBE_DATA_DIRECTORY="$work/data-$exchanges" POLYVIBE_CREATION_REPORT="$work/report-$exchanges.json"
  export VIBE_MOCK_TRANSCRIPT_DIRECTORY="$work/transcripts-$exchanges"
  mkdir "$VIBE_DATA_DIRECTORY" "$VIBE_MOCK_TRANSCRIPT_DIRECTORY"
  export LATENCY_TRANSCRIPT="$VIBE_MOCK_TRANSCRIPT_DIRECTORY/mock-latency.jsonl"
  /usr/bin/python3 "$scripts/latency_conversation.py" write "$exchanges"
  "$executable" >"$output/app.log" 2>&1 &
  app=$!
  typed=0
  expect "r['sessions'] == 0 and r['active']"
  xdotool key ctrl+shift+n
  expect "r['stage'] == 'draft' and r['promptFocused']"
  ask "folder $work/project"
  xdotool type --delay 30 Latency
  expect "r['prompt'] == 'Latency' and r['canCreate']"
  xdotool key Return
  expect "r['stage'] == 'none' and 'Latency' in r['running'] and r['composerReady']"
  sleep 4
  name=$([[ "$exchanges" == 0 ]] && echo "new session" || echo "$exchanges exchanges")
  measure "$name, short text" "$exchanges-short"
  /usr/bin/python3 "$scripts/latency_conversation.py" follow 0.4 &
  writer=$!
  sleep 1
  measure "$name, short text, agent writing" "$exchanges-writing" --again
  kill "$writer"
  writer=
  sleep 2
  measure "$name, long text" "$exchanges-long" --again --fill
  kill "$app" && wait "$app" 2>/dev/null || true
  app=
done
/usr/bin/python3 "$scripts/latency-summary.py" ${LATENCY_LIMIT:+--limit "$LATENCY_LIMIT"}
