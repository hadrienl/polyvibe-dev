#!/bin/bash
# The web view on Linux (#506), launched for real under a headless sway: tabs, back and forward, a
# sign-in window, the microphone and the camera asked (WebKit's made-up devices), cookies kept over
# a restart and apart for each project. Then launched as without WebKitGTK: the window says what to
# install. Each run writes a report and is screenshotted.
#
# Usage: web-linux.sh <Polyvibe executable> <output folder>
set -u

if [[ -z "${WEB_IN_SESSION:-}" ]]; then
  WEB_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi

executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
scripts=$(dirname "$(realpath "$0")")
fixture="$scripts/../../Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json"
status=0
data=$(mktemp -d)
python3 "$scripts/shell-unarchive.py" <"$fixture" >"$data/sessions.json"

export XDG_RUNTIME_DIR
XDG_RUNTIME_DIR=$(mktemp -d)
chmod 700 "$XDG_RUNTIME_DIR"
printf 'output HEADLESS-1 resolution 1600x1000 scale 1\ndefault_border none\n' >"$output/sway.conf"
WAYLAND_DISPLAY='' WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
  sway -c "$output/sway.conf" >"$output/sway.log" 2>&1 &
sway=$!
for _ in $(seq 1 50); do
  socket=$(cd "$XDG_RUNTIME_DIR" && ls wayland-? 2>/dev/null | head -n 1)
  [[ -n "$socket" ]] && break
  sleep 0.1
done
export WAYLAND_DISPLAY=$socket
# A keyboard on the seat for the whole run, as in shell-linux.sh.
keyboard=$(mktemp -d)/keyboard
mkfifo "$keyboard"
wtype - <"$keyboard" >/dev/null 2>&1 &
exec 3>"$keyboard"
python3 "$scripts/web-pages.py" 8506 8507 2>"$output/pages.log" &
pages=$!

field() {
  local report=$1 key=$2
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]) or "")' "$report" "$key" 2>/dev/null
}

resize() {
  local pid=$1 width=$2
  swaymsg "[pid=$pid] floating enable, resize set width $width px height 900 px, move position 0 0" \
    >/dev/null 2>&1
}

# The container has neither the user namespaces WebKit's sandbox needs nor a GPU: both are turned
# off here only, never by the application.
launch() {
  local name=$1 seen="" waiting
  shift
  local report="$output/report-$name.json"
  echo "== $name"
  env VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off GDK_BACKEND=wayland \
    WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 WEBKIT_DISABLE_DMABUF_RENDERER=1 \
    POLYVIBE_WEB_MOCK_DEVICES=1 POLYVIBE_WEB_PROOF=http://127.0.0.1:8506 \
    POLYVIBE_WEB_REPORT="$report" "$@" "$executable" >"$output/run-$name.log" 2>&1 &
  local pid=$!
  for _ in $(seq 1 900); do
    kill -0 "$pid" 2>/dev/null || { echo "Polyvibe ended early."; status=1; break; }
    waiting=$(field "$report" waiting)
    if [[ "$waiting" == return ]]; then wtype -k Return; sleep 1; fi
    # Asked again until it is done: a window does not go under what its content needs, which is less
    # once the session and the web view take turns.
    case "$waiting" in
      narrow) resize "$pid" 1000 ;;
      wide) resize "$pid" 1500 ;;
    esac
    if [[ -n "$waiting" && "$waiting" != "$seen" ]]; then
      seen=$waiting
      sleep 0.5
      grim "$output/$name-$waiting.png"
    fi
    [[ "$(field "$report" done)" == True ]] && break
    sleep 0.1
  done
  grim "$output/$name-end.png"
  swaymsg "[pid=$pid] kill" >/dev/null 2>&1
  timeout 20 tail --pid="$pid" -f /dev/null || { kill -9 "$pid"; echo "Stopped by force."; status=1; }
  tail -n 30 "$output/run-$name.log"
  cat "$report" && echo
}

export SWAYSOCK
SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock | head -n 1)
launch first
launch second
(cd "$output" && python3 "$scripts/web-check.py") || status=1

launch missing POLYVIBE_WEB_MISSING=1
if [[ "$(field "$output/report-missing.json" missing)" == *"apt install"* ]]; then
  echo "OK: without WebKitGTK, the command to install it"
else
  echo "FAILED: without WebKitGTK, the command to install it"
  status=1
fi

# The agents' tools (#507): a stand-in for Claude Code, installed where its installer puts it, in a
# session of its own. The other site is this computer under a name that is not its own.
agent="$output/agent"
mkdir -p "$agent/project" "$data/home/.local/bin"
away=http://web.polyvibe.test:8506
grep -q web.polyvibe.test /etc/hosts || echo "127.0.0.1 web.polyvibe.test" >>/etc/hosts
printf '#!/bin/sh\nexec "%s" "%s" "%s" http://127.0.0.1:8506 %s "$@"\n' \
  "$(command -v python3)" "$scripts/web-agent.py" "$agent" "$away" >"$data/home/.local/bin/claude"
chmod 755 "$data/home/.local/bin/claude"
launch agent POLYVIBE_WEB_AGENT="$agent" HOME="$data/home" CLAUDE_CONFIG_DIR="$data/home/.claude"
python3 "$scripts/web-agent-check.py" "$output/report-agent.json" "$agent" "$away" || status=1

exec 3>&-
kill "$pages" "$sway"
exit "$status"
