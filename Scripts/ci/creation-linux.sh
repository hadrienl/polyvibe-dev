#!/bin/bash
# A session created in the real window (#497), under Xvfb and a window manager, over 500 sessions:
# real keys and clicks (xdotool), the state read from `CreationProof`'s report. Two sessions of the
# mock agent are created from a real folder, the first is found with Open Quickly and its request
# answered from the palette, then from the floating panel while another application has the keyboard.
# The system's folder picker is the only step answered for the user: it is a window of the portal.
#
# Usage: creation-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${CREATION_IN_SESSION:-}" ]]; then
  CREATION_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
data=$(mktemp -d)
project="$data/My project"
mkdir "$project"
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND"' ERR
/usr/bin/python3 "$repository/Scripts/ci/creation-sessions.py" 500 \
  <"$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  >"$data/sessions.json"
export DISPLAY=:95 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_BEHAVIOUR=--hold
export POLYVIBE_CREATION_REPORT="$output/report.json"
rm -f "$POLYVIBE_CREATION_REPORT"
Xvfb :95 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:95 >"$output/metacity.log" 2>&1 &
pids+=($!)
sleep 1
"$executable" >"$output/app.log" 2>&1 &
app=$!
pids+=("$app")

shot() { import -window root "$output/creation-$1.png"; }
fail() {
  shot failed
  cat "$POLYVIBE_CREATION_REPORT" "$output/app.log"
  echo "FAILED: $1"
  exit 1
}
# Waits for the report to say `$2`, a Python expression over `r`, thirty seconds at most.
expect() {
  for _ in $(seq 1 300); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_CREATION_REPORT" "$2" 2>/dev/null; then
      echo "OK: $1"
      return
    fi
    kill -0 "$app" 2>/dev/null || fail "the application ended ($1)"
    sleep 0.1
  done
  fail "$1"
}
ask() {
  echo "$1" >"$POLYVIBE_CREATION_REPORT.part"
  mv "$POLYVIBE_CREATION_REPORT.part" "$POLYVIBE_CREATION_REPORT.command"
}
create() {
  xdotool key ctrl+shift+n
  expect "Ctrl+Shift+N opens a draft, the caret in its prompt" \
    "r['stage'] == 'draft' and r['promptFocused'] and not r['prompt']"
  ask "folder $project"
  xdotool type --delay 30 "$1"
  expect "the prompt is typed, the folder and the agent chosen" \
    "r['prompt'] == '$1' and r['canCreate']"
  shot "draft-$1"
  xdotool key Return
  expect "Enter creates $1 and launches its agent" \
    "r['stage'] == 'none' and r['selected'] == '$1' and '$1' in r['running'] and '$1' in r['listening']"
}

expect "500 sessions are shown" "r['sessions'] == 500 and r['active']"
# Moves the pointer, or clicks, where the report says, in the active window.
point_at() {
  local x y
  read -r x y < <(/usr/bin/python3 -c 'import json, sys
print(*[round(x) for x in json.load(open(sys.argv[1]))[sys.argv[2]]])' "$POLYVIBE_CREATION_REPORT" "$1")
  xdotool mousemove --window "$(xdotool getactivewindow)" "$x" "$y"
}
click() {
  point_at "$1"
  xdotool click 1
}
create Background
create Front
expect "both sessions are kept" "r['sessions'] == 502"

xdotool key ctrl+shift+p
expect "Ctrl+Shift+P opens Open Quickly, the caret in its field" \
  "r['stage'] == 'quickOpen' and r['quickFocused']"
measured=0
for text in S Se "Session 4" "Session 42" "Session 499"; do
  ask "find $text"
  measured=$((measured + 1))
  expect "\"$text\" is found" "len(r['quickMilliseconds']) == $measured and r['quickRows']"
done
/usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
for name in ("quickSearching", "quickMilliseconds"): print(name, [round(x, 1) for x in r[name]])' \
  "$POLYVIBE_CREATION_REPORT"
# A debug build, or a machine at work, is not what the limit is about: CREATION_LIMIT_MS raises it.
expect "Open Quickly answers over 500 sessions in under ${CREATION_LIMIT_MS:-100} ms" \
  "max(r['quickMilliseconds']) < ${CREATION_LIMIT_MS:-100}"
xdotool key ctrl+a
xdotool type --delay 30 backgr
expect "the session created is found" "r['quickText'] == 'backgr' and r['quickRows'] == ['Background']"
shot quick-open
xdotool key Return
expect "Enter goes to it" "r['stage'] == 'none' and r['selected'] == 'Background'"
xdotool key ctrl+shift+p
expect "Open Quickly opens again" "r['quickFocused'] and not r['quickText']"
# The session under the panel does not take the keyboard.
xdotool key Tab shift+Tab shift+Tab
xdotool type --delay 30 Front
expect "the other session is found" "r['quickRows'][:1] == ['Front']"
xdotool key Return
expect "Enter goes to the other" "r['stage'] == 'none' and r['selected'] == 'Front'"

# A long text makes the field grow to a limit, then scrolls: never over its buttons (#892).
in_place="r['composerRoom'] >= 40 and r['composerCaret']"
for size in 1100x760 760x600; do
  ask "size $size"
  # GTK stops at the narrowest its content fits in: 893 with this machine's wide font, for the buttons
  # of a session at work.
  expect "the window is $size, or as narrow as it goes" \
    "${size%x*} - 60 <= r['windowWidth'] <= max(${size%x*} + 60, 893)"
  ask "compose 0"
  expect "an empty message, two lines high" "not r['composerText'] and 55 <= r['composerHeight'] <= 65 and $in_place"
  ask "compose 260"
  expect "a longer one makes the field grow" "len(r['composerText']) == 260 and 65 < r['composerHeight'] <= 181 and $in_place"
  ask "compose 5000"
  expect "a very long one scrolls in it" "len(r['composerText']) == 5000 and 170 <= r['composerHeight'] <= 181 and $in_place"
  shot "long-message-$size"
done
ask "compose 0"
expect "it is low again once empty" "not r['composerText'] and r['composerHeight'] <= 65 and $in_place"
ask "size 1100x760"
expect "the window is wide again" "1040 <= r['windowWidth'] <= 1160"

# The header bar's button of the web view (#918), clicked: beside the session once the sidebar leaves
# it the room, in turn with it otherwise, as on the Mac; it follows the shortcut too.
hidden="r['webButton'].startswith('Show Web View') and r['webShown'] == 'hidden'"
open="r['webButton'].startswith('Hide Web View') and r['webShown']"
expect "the web view's button offers to show it, with its shortcut" \
  "$hidden and 'Alt+Shift+B' in r['webButton'] and r['webButtonPoint']"
sleep 1
shot web-button-hidden
click webButtonPoint
expect "a click shows the web view, in turn with the session" "$open == 'inTurn(showsWeb: true)'"
sleep 1
shot web-button-in-turn
click webButtonPoint
expect "another shows the session, the web view still open" "$open == 'inTurn(showsWeb: false)'"
xdotool key alt+shift+b
expect "the shortcut shows the web view again" "$open == 'inTurn(showsWeb: true)'"
xdotool key alt+shift+0
expect "the sidebar folded, they are side by side" "$open == 'beside'"
sleep 1
shot web-button-beside
click webButtonPoint
expect "a click hides the web view" "$hidden"
xdotool key alt+shift+b
expect "the shortcut shows it, and the button says so" "$open == 'beside'"
xdotool key alt+shift+b
expect "the shortcut hides it, and the button says so" "$hidden"
xdotool key alt+shift+0
expect "the sidebar is back" "r['sidebarShown']"

# Every account's quotas (#920), beside it: the mock agent has no account to tell.
expect "the quotas' button says what it knows" \
  "r['quotasButton'] == 'Quotas, no figure yet' and r['quotasButtonPoint'] and not r['quotasOpen']"
click quotasButtonPoint
expect "a click opens the quotas" \
  "r['quotasOpen'] and r['quotasCaptions'] == ['No account can tell its quota.']"
sleep 1
shot quotas
xdotool key Escape
expect "Escape closes them" "not r['quotasOpen']"

# The session's aside (#921), beside them: asked with the keyboard, answered by the mock agent.
aside() { expect "$1" "(lambda a, b: $2)(r['aside'], r['asideButton'])"; }
aside "the aside's button is offered, empty" \
  "b == ['enabled', 'outline', 'bare', 'Aside'] and r['asideButtonPoint'] and not a['open']"
click asideButtonPoint
aside "a click opens the aside, the caret in its field" \
  "a['open'] and not a['detached'] and a['hasKeyboard'] and not a['messages']"
sleep 1
shot aside-empty
xdotool type --delay 30 "Is it safe"
aside "the question is written there, and not to the session" \
  "a['field'] == 'Is it safe' and not r['composerDraft']"
xdotool key Return
aside "Enter asks it, and it is answered" \
  "len(a['messages']) == 2 and 'Is it safe' in a['messages'][0] and 'Mock aside on' in a['messages'][1] and not a['answering'] and not a['failure'] and not a['field'] and b[1] == 'filled'"
sleep 1
shot aside
xdotool key Escape
aside "Escape closes it, and its button stays filled" "not a['open'] and b[:3] == ['enabled', 'filled', 'bare']"
sleep 0.5
click asideButtonPoint
aside "it is as it was left" "a['open'] and len(a['messages']) == 2 and a['blocksDrawn'] == 2 and a['hasKeyboard']"
ask "aside detach"
aside "it goes to a window of its own" "a['open'] and a['detached'] and a['blocksDrawn'] == 2"
sleep 1
import -window root "$output/linux-aside-window.png"
ask "aside erase"
aside "erased, it is empty and its button too" "a['open'] and not a['messages'] and b[1] == 'outline'"
ask "aside attach"
aside "it goes back under its button" "a['open'] and not a['detached'] and a['hasKeyboard']"
xdotool key Escape
aside "Escape closes it again" "not a['open']"
# From a message, whose control is under it.
ask "sample 6"
sleep 1
shot aside-control
ask "aside quote"
aside "a message is asked about in the aside" "a['open'] and a['quote'] and a['hasKeyboard']"
sleep 1
shot aside-quote
xdotool key Escape
aside "Escape closes it once more" "not a['open']"
ask "select Background"
expect "another session is shown" "r['selected'] == 'Background'"
ask "select Front"
expect "the session has its own conversation again" "r['selected'] == 'Front'"

# The sidebar folded, the palette is out of sight: the request opens it.
xdotool key alt+shift+0
expect "Alt+Shift+0 folds the sidebar" "not r['sidebarShown']"
ask "ask Background"
expect "a request that waits opens the sidebar" "r['sidebarShown']"
expect "a request of the session in the background is in the palette" "r['cards'] == ['Background']"
shot palette
xdotool key alt+shift+p
sleep 1
# "Show All" has the keyboard first, then "Allow".
xdotool key Tab space
expect "Alt+Shift+P, Tab then Space answers it" "not r['cards'] and r['outcome']"
expect "the session on screen is the same, the panel hidden" "r['selected'] == 'Front' and not r['panel']"

# Folded again while a request waits, the header bar says so (#922): its button shows the palette,
# the keyboard on its card.
expect "no button of the requests while none waits" "r['requestsButton'] == ''"
ask "ask Background"
expect "another request comes" "r['cards'] == ['Background'] and r['requestsButton'] == ''"
xdotool key alt+shift+0
expect "the sidebar folded, a button says that a request waits" \
  "not r['sidebarShown'] and r['requestsButton'] == 'Pending requests: 1' and r['requestsButtonPoint']"
sleep 1
shot requests-button
click requestsButtonPoint
expect "a click shows the palette, and the button goes" "r['sidebarShown'] and r['requestsButton'] == ''"
sleep 1
xdotool key Tab space
expect "the card has the keyboard: Tab then Space answers it" "not r['cards'] and r['selected'] == 'Front'"

# The request of the session on screen: in its conversation, answered there (#886).
ask "ask Front"
expect "the conversation shows its session's request, and the sidebar that it waits" \
  "r['conversationCard'].get('answers', 0) >= 2 and r['waiting'] == ['Front'] and not r['cards']"
sleep 1
shot conversation-request
# Talked over in the aside (#921), it still waits for its answer.
ask "aside request"
aside "what the agent asks opens the aside" "a['open'] and a['hasKeyboard'] and r['waiting'] == ['Front']"
xdotool key Escape
aside "the aside is closed, the request still there" \
  "not a['open'] and r['conversationCard'].get('answers', 0) >= 2"
xdotool key alt+shift+p
sleep 1
xdotool key Tab space
expect "Alt+Shift+P, Tab then Space answers it in the conversation" \
  "not r['conversationCard'] and r['outcome'].startswith('Allowed') and not r['waiting']"
# A menu no hook reports: said all the same, its terminal a button away.
ask "menu Front"
expect "a menu nobody knows is said to wait" \
  "r['conversationCard'].get('terminalOnly') and r['waiting'] == ['Front']"
sleep 1
shot conversation-menu
xdotool key alt+shift+p
sleep 1
xdotool key space
expect "its button shows the agent's terminal" "r['showsTerminal']"
sleep 1
shot conversation-terminal
# Enough lines for the menu to leave the foot of the screen.
for _ in 1 2 3 4; do
  xdotool type --delay 30 "Vanilla"
  xdotool key Return
done
expect "answered in the terminal, it waits no more" "not r['conversationCard'] and not r['waiting']"
ask "present conversation"
expect "the conversation is back" "not r['showsTerminal']"

# The menu of the agent, under the conversation, while its agent runs (#901): its models are there, and
# the one chosen reaches the agent.
expect "the menu of the agent lists its models" \
  "'Front' in r['running'] and 'Mock Deep' in r['agentMenu'] and r['agentModel'] == 'mock-fast' and r['agentMenuPoint']"
open_agent_menu() {
  click agentMenuPoint
  expect "a click opens it" "r['agentMenuOpen']"
}
open_agent_menu
# Longer than the composer goes on asking for the keyboard, once the conversation is back.
sleep 2
shot agent-menu
expect "it keeps the keyboard" "r['agentMenuKeyboard'] and not r['composerFocused']"
# "Switch To", its only entry to press, has the focus as it opens: Down would take it away. Then, under
# the way back, "Mock Fast" and "Mock Deep".
xdotool key Return
sleep 1
shot agent-models
xdotool key Down
xdotool key Down
sleep 1
shot agent-model-chosen
xdotool key Return
expect "the switch opens on the model chosen" \
  "r['stage'] == 'switching' and r['switch'] == {'model': 'mock-deep', 'ready': True}"
sleep 1
shot agent-switch
expect "it has the keyboard" "r['switchFocused']"
xdotool key ctrl+Return
expect "Ctrl+Enter starts the agent again with that model" \
  "r['stage'] == 'none' and r['selected'] == 'Front' and 'Front' in r['running'] and r['agentModel'] == 'mock-deep'"
expect "the menu says so" "'✓ Mock Deep' in r['agentMenu'] and not r['agentMenuOpen']"

# Left open, it goes with its session, and with its button; it opens again after.
sleep 1
open_agent_menu
ask "select Background"
expect "another session closes it" "r['selected'] == 'Background' and not r['agentMenuOpen']"
ask "select Front"
expect "the session is back" "r['selected'] == 'Front' and r['agentMenuPoint']"
sleep 1
open_agent_menu
ask "button hidden"
expect "its button hidden closes it" "not r['agentMenuOpen']"
ask "button shown"
sleep 1
expect "its button is back" "r['agentMenuPoint']"
open_agent_menu
xdotool key Escape
expect "Escape closes it" "not r['agentMenuOpen']"

# The windows without a frame on screen: tooltips and menus.
popups() {
  local id
  for id in $(xwininfo -root -children | grep -oE '^ +0x[0-9a-f]+'); do
    xwininfo -id "$id" 2>/dev/null | awk -v id="$id" '
      /Width:/ {width = $2} /Height:/ {height = $2}
      /Map State: IsViewable/ {viewable = 1} /Override Redirect State: yes/ {popup = 1}
      END {if (viewable && popup && width > 20 && height > 10) print id}'
  done
}
# The pointer rests on the button: its tooltip, which a key hides. The pointer does not move until
# another application covers the window: GTK then opened the tooltip over it (#928).
xdotool mousemove 5 5
sleep 1
point_at agentMenuPoint
sleep 1.5
[[ -n "$(popups)" ]] || fail "the button under the pointer shows no tooltip"
echo "OK: the button under the pointer shows its tooltip"
xdotool key shift
sleep 1

# Off by default, as on the Mac.
ask "panel on"
# Another application in front: the panel shows over it and leaves it the keyboard.
xterm -geometry 200x60+0+0 -T Other -e sleep 600 >"$output/xterm.log" 2>&1 &
pids+=($!)
mapfile -t others < <(timeout 20 xdotool search --sync --onlyvisible --name '^Other$')
other=${others[0]:-}
[[ -n "$other" ]] || fail "the other application's window is not found"
xdotool windowactivate "$other"
expect "Polyvibe is no longer in front" "not r['active']"
sleep 1
[[ -z "$(popups)" ]] || fail "a tooltip of Polyvibe is over the other application"
echo "OK: no tooltip is left over the other application"
ask "ask Background"
expect "the panel shows the request" "r['panel'] and r['panelAnswer']"
sleep 1
shot panel
[[ "$(xdotool getactivewindow)" == "$other" ]] || fail "the panel took the keyboard"
echo "OK: the other application keeps the keyboard"
panel=$(xdotool search --onlyvisible --name '^Pending Requests$' | tail -1 || true)
[[ -n "$panel" ]] || fail "the panel's window is not found"
state=$(xprop -id "$panel" _NET_WM_STATE _NET_WM_WINDOW_TYPE)
echo "$state"
[[ "$state" == *_NET_WM_STATE_ABOVE* && "$state" == *_NET_WM_WINDOW_TYPE_UTILITY* ]] \
  || fail "the panel is not above the others"
xdotool windowraise "$other"
sleep 1
top=$(xprop -root _NET_CLIENT_LIST_STACKING | tr -d ',' | awk '{print $NF}')
[[ $((top)) == "$panel" ]] || fail "the panel ($panel) is under another window ($((top)))"
echo "OK: the panel stays above the window raised"
click_in_panel() {
  local x y
  read -r x y < <(/usr/bin/python3 -c 'import json, sys
print(*[round(x) for x in json.load(open(sys.argv[1]))[sys.argv[2]]])' "$POLYVIBE_CREATION_REPORT" "$1")
  xdotool mousemove --window "$panel" "$x" "$y" click 1
}
# The avatar (#510): it speaks and blinks, and a click on it folds the requests.
expect "the avatar moves in the panel, its mouth with it" \
  "len(r['avatarExpressions']) >= 3 and any(x.startswith('mouth') for x in r['avatarExpressions'])"
click_in_panel panelAvatar
expect "a click on the avatar folds the requests" \
  "r['panel'] and r['panelFolded'] and not r['panelAnswer'] and r['panelAvatar']"
sleep 1
shot panel-folded
click_in_panel panelAvatar
expect "another shows them again" "not r['panelFolded'] and r['panelAnswer']"
sleep 1
click_in_panel panelAnswer
expect "a click in the panel answers" "not r['cards'] and r['outcome']"
if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
