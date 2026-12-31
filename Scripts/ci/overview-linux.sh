#!/bin/bash
# The overview beside the conversation (#903), in French, in GNOME's light then dark at the same time:
# clicked, dragged, scrolled and walked through with the keyboard for real (xdotool), a bookmark set and
# the moments gone through with their shortcuts, the setting that hides it, the system's scroll bar
# then back. The state is read from `CreationProof`'s report; the screenshots are for a person to judge.
#
# Usage: overview-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${OVERVIEW_MODE:-}" ]]; then
  failed=0
  mkdir -p "$2"
  OVERVIEW_MODE=light OVERVIEW_DISPLAY=:96 dbus-run-session -- "$0" "$@" >"$2/light.log" 2>&1 &
  light=$!
  OVERVIEW_MODE=dark OVERVIEW_DISPLAY=:97 dbus-run-session -- "$0" "$@" >"$2/dark.log" 2>&1 &
  dark=$!
  wait "$light" || failed=1
  wait "$dark" || failed=1
  echo "In light:"; cat "$2/light.log"
  echo "In dark:"; cat "$2/dark.log"
  exit "$failed"
fi
executable=$(realpath "$1")
output=$(realpath "$2")
scripts=$(realpath "$(dirname "$0")")
mode=$OVERVIEW_MODE
work=$(mktemp -d)
app= pids=()
cleanup() {
  for pid in "$app" "${pids[@]}"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT
export DISPLAY=$OVERVIEW_DISPLAY GDK_BACKEND=x11 VIBE_TERMINAL_HOST=off VIBE_ENABLE_MOCK_AGENT=only
export VIBE_MOCK_BEHAVIOUR="--hold --session-id mock-overview" LANGUAGE=fr LC_ALL=C.UTF-8
export XDG_CONFIG_HOME="$work/config" VIBE_DATA_DIRECTORY="$work/data"
export VIBE_MOCK_TRANSCRIPT_DIRECTORY="$work/transcripts" POLYVIBE_CREATION_REPORT="$work/report.json"
mkdir -p "$XDG_CONFIG_HOME/gtk-4.0" "$work/project" "$work/data" "$work/transcripts"
printf '[Settings]\ngtk-font-name=Cantarell 11\ngtk-icon-theme-name=Adwaita\n' \
  >"$XDG_CONFIG_HOME/gtk-4.0/settings.ini"
echo "$mode" >"$work/mode"
/usr/bin/python3 "$scripts/settings-portal.py" "$work/mode" >"$output/portal-$mode.log" 2>&1 &
pids+=($!)
Xvfb "$DISPLAY" -screen 0 1400x900x24 -noreset >"$output/xvfb-$mode.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display="$DISPLAY" >"$output/metacity-$mode.log" 2>&1 &
pids+=($!)
/usr/bin/python3 "$scripts/overview_conversation.py" 300 >"$work/transcripts/mock-overview.jsonl"

shot() {
  local name=$1
  sleep 1
  import -window root "$output/overview-linux-$name-$mode.png"
}
fail() {
  local what=$1
  shot failed
  /usr/bin/python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["overview"])' \
    "$POLYVIBE_CREATION_REPORT" || true
  tail -40 "$output/app-$mode.log"
  echo "FAILED: $what"
  exit 1
}
# Waits for `$2`, a Python expression over the report `r` and its overview `o`, twenty seconds at most.
expect() {
  for _ in $(seq 1 200); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
o = r["overview"]
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_CREATION_REPORT" "$2" 2>/dev/null; then
      echo "OK: $1"
      return
    fi
    kill -0 "$app" 2>/dev/null || fail "the application ended ($1)"
    sleep 0.1
  done
  fail "$1"
}
value() {
  /usr/bin/python3 -c 'import json, sys
o = json.load(open(sys.argv[1]))["overview"]
print(eval(sys.argv[2]))' "$POLYVIBE_CREATION_REPORT" "$1"
}
ask() {
  printf '%s\n' "$1" >"$POLYVIBE_CREATION_REPORT.part"
  mv "$POLYVIBE_CREATION_REPORT.part" "$POLYVIBE_CREATION_REPORT.command"
  sleep 0.6
}
# framed <y>: whether the frame is centred there, a part of the overview's height.
framed() { echo "abs(o['frame'][0] + o['frame'][1] / 2 - $1 * o['height']) < 8"; }
# The page's messages written again, as a setting that changes them all does: each keeps its style.
styles() {
  ask "overview unread"
  expect "the styles are to be read" "o['misstyled'] == -1"
  ask "overview styles"
  expect "the styles are read" "o['misstyled'] >= 0"
  echo "Spans in another style than theirs: $(value "o['misstyled']")"
  expect "written again, the text keeps its styles" "o['misstyled'] == 0"
}
# point <x> <y>: over the overview, from its left and as a part of its height.
point() {
  local x y
  x=$(value "round(o['area'][0] + $1)")
  y=$(value "round(o['area'][1] + (o['area'][3] - o['area'][1]) * $2)")
  xdotool mousemove --window "$window" "$x" "$y"
  sleep 0.3
}

"$executable" >"$output/app-$mode.log" 2>&1 &
app=$!
expect "the window is there" "r['sessions'] == 0 and r['active']"
xdotool key ctrl+shift+n
expect "a draft" "r['stage'] == 'draft' and r['promptFocused']"
ask "folder $work/project"
xdotool type --delay 30 Panier
expect "the session can be created" "r['prompt'] == 'Panier' and r['canCreate']"
xdotool key Return
expect "the session is created" "r['stage'] == 'none' and 'Panier' in r['running'] and r['composerReady']"
window=$(xdotool search --onlyvisible --name Polyvibe | tail -1)
expect "the overview is beside the conversation, framed at its end, the scroll bar gone" \
  "o['shown'] and o['progress'] > 99 and o['frame'] and len(o['icons']) > 5 and not o['scrollBar']"
sleep 1
shot end

# The days, the command to run and the way back to the end (#913).
expect "the days are named, and nothing leads to the end one is at" \
  "o['days'] >= 1 and o['unseen'] == -1 and o['canRun'] and o['runPoint'] and o['commands'] == 0"
# at <key>: the pointer over what the report places there.
at() {
  local x y
  x=$(value "round(o['$1'][0])")
  y=$(value "round(o['$1'][1])")
  xdotool mousemove --window "$window" "$x" "$y"
  sleep 1
}
at runPoint
shot run
xdotool click 1
expect "a click runs the command in the session, once" "o['commands'] == 1"
expect "read at its end, the page follows it" "o['unseen'] == -1 and o['progress'] > 99"
point -300 0.5
xdotool click --repeat 12 --delay 40 4
expect "scrolled up, an arrow leads back to the end" "o['unseen'] == 0 and o['wayToEndPoint']"
shot arrow
/usr/bin/python3 "$scripts/overview_conversation.py" more 3 >>"$work/transcripts/mock-overview.jsonl"
expect "it counts the messages that arrive" "o['unseen'] == 3"
shot counter
at wayToEndPoint
xdotool click 1
expect "a click goes back to the end, and the button goes" \
  "o['unseen'] == -1 and o['progress'] > 99 and o['commands'] == 1"
shot back

# An image pasted, a table wider than the page, and a bookmark on a passage of a message (#913).
/usr/bin/python3 "$scripts/overview_conversation.py" picture \
  >>"$work/transcripts/mock-overview.jsonl"
expect "the image is shown and the table's cells wrap, the page at its end" \
  "o['pictures'] == 1 and o['wrappedCells'] >= 9 and o['progress'] > 99 and o['area'][1] < o['passagePoint'][1] < o['area'][3]"
shot picture
at passagePoint
shot offer
xdotool click 1
expect "a click beside the last passage marks it, not the message" \
  "o['bookmarks'] == 1 and len(o['marked']) == 1 and o['marked'][0] > 0"
shot passage
x=$(value "round(o['passagePoint'][0] + 60)")
xdotool mousemove --window "$window" "$x" "$(value "round(o['passagePoint'][1])")"
sleep 0.5
xdotool click 3
shot menu
xdotool key Escape
at passagePoint
xdotool click 1
expect "a second click takes it away" "o['bookmarks'] == 0 and not o['marked']"
ask "focus composer"

# The older messages are drawn closer: the middle of the drawing is not that of the conversation.
point 40 0.1
xdotool click 1
expect "a click far up goes there, the messages around it written" "$(framed 0.1) and not o['atEnd']"
point 40 0.5
xdotool click 1
expect "a click in the middle goes there" "$(framed 0.5) and o['progress'] < 99"
shot middle
xdotool mousedown 1
for part in 0.4 0.3 0.2 0.1 0.05 0; do point 40 "$part"; done
expect "dragged up, the frame reaches the first message" "o['progress'] == 0"
xdotool mouseup 1
xdotool click --repeat 5 --delay 60 5
expect "the wheel over it scrolls the messages" "0 < o['progress'] < 20"

ask "overview focus"
expect "it takes the keyboard" "o['focused']"
xdotool key End
expect "End goes to the last message" "o['progress'] > 99 and o['atEnd']"
sleep 0.5
last=$(value "o['progress']")
xdotool key Page_Up
expect "Page Up goes back a page" "$last - 5 < o['progress'] < $last"
# The older messages are written over a page read up to its top.
xdotool key End
expect "End again" "o['progress'] > 99 and o['page'] <= 62"
xdotool click --repeat 250 --delay 12 4
expect "read up to its top, the page takes the messages before it" "o['page'] > 62 and o['progress'] < 95"
styles
ask "overview focus"
xdotool key Home
expect "Home goes to the first message" "o['progress'] == 0"
shot keyboard

ask "focus composer"
point 40 0.3
xdotool click 1
expect "a click brings a message up" "$(framed 0.3)"
drawn=$(value "o['drawings']")
xdotool key ctrl+shift+b
expect "Ctrl+Shift+B sets a bookmark, and says so in French" \
  "o['bookmarks'] == 1 and o['drawings'] > $drawn and r['announced'] == 'Signet ajouté'"
# The next one may be the bookmark, in the message at the top: the one after is in another.
xdotool key alt+shift+j
expect "Alt+Shift+J brings the next moment up, lights it, and says it" "o['lit'] and '·' in r['announced']"
sleep 1
top=$(value "o['top']")
xdotool key alt+shift+j
expect "Alt+Shift+J again goes on to another message" \
  "o['top'] != '$top' and o['lit'] and '·' in r['announced']"
xdotool key alt+shift+k
expect "Alt+Shift+K comes back" "o['top'] == '$top'"
# Off the overview: the moments under the pointer would hide the message.
point -300 0.5
expect "no moments away from the overview" "o['previews'] == 0"
shot bookmark
point 9 "$(value "o['icons'][len(o['icons']) // 2] / o['height']")"
expect "the pointer on an icon shows its moments" "o['previews'] > 0"
shot preview
point -300 0.5
expect "and hides them as it leaves" "o['previews'] == 0"
point 40 "$(value "-14 / o['height']")"
xdotool click 1
expect "the menu over it has the kinds of moments" "o['kinds'] >= 4"
shot kinds
xdotool key Escape

top=$(value "o['top']")
ask "overview off"
expect "hidden by its setting, the scroll bar is back" "not o['shown'] and o['scrollBar']"
# The scroll bar fades away when nothing moves.
(for _ in $(seq 1 12); do xdotool click 5 click 4; sleep 0.1; done) &
turns=$!
shot hidden
wait "$turns"
sleep 0.5
ask "overview on"
expect "shown again, the bookmark kept" "o['shown'] and not o['scrollBar'] and o['bookmarks'] == 1"
expect "the reader's place kept too" "o['top'] == '$top'"
styles
xdotool windowsize "$window" 860 600
sleep 2
expect "in a narrow window it is still there" "o['shown'] and o['area'][2] - o['area'][0] >= 50"
shot narrow
drawn=$(value "o['drawings']")
ask "sample 2000"
expect "2,000 messages are drawn without holding the window" \
  "o['shown'] and o['blocks'] > 1000 and o['drawings'] > $drawn and o['slowestDrawing'] < 100"
value "'The longest drawing took %.1f ms' % o['slowestDrawing']"
