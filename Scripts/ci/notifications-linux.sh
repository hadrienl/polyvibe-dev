#!/bin/bash
# The notifications, the alert sounds and the number on the icon (#508) in the real window, under
# Xvfb and a window manager, with another application in front. The desktop's service is played by
# notification-server.py, which answers as a click does: KDE's, then GNOME's. The sounds go to a
# PulseAudio output without a speaker, recorded: what is heard is measured.
#
# Usage: notifications-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${NOTIFICATIONS_IN_SESSION:-}" ]]; then
  mkdir -p "$2"
  for desktop in KDE GNOME; do
    # GNOME's run in German, whose long words make the settings' pages the widest.
    language=en
    [[ "$desktop" == KDE ]] || language=de
    # KDE's run without the accessibility bus, as on a bare desktop: the session starts no service.
    # Anything announced to a screen reader ended the application there.
    session=(dbus-run-session)
    if [[ "$desktop" == KDE ]]; then
      grep -v '<standard_session_servicedirs' /usr/share/dbus-1/session.conf >"$2/session.conf"
      session+=(--config-file="$(realpath "$2/session.conf")")
    fi
    NOTIFICATIONS_IN_SESSION=1 XDG_CURRENT_DESKTOP=$desktop LANGUAGE=$language \
      "${session[@]}" -- "$0" "$1" "$2/${desktop,,}"
  done
  exit
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
desktop=${XDG_CURRENT_DESKTOP,,}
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
export DISPLAY=:96 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_BEHAVIOUR=--hold
export POLYVIBE_CREATION_REPORT="$output/report.json"
# systemd's place is held by notification-server.py, which says when the session is locked.
export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export GSETTINGS_BACKEND=keyfile XDG_CONFIG_HOME="$data/config" XDG_RUNTIME_DIR="$data/run"
mkdir -p "$XDG_CONFIG_HOME"
mkdir -m 700 "$XDG_RUNTIME_DIR"
calls="$output/calls.jsonl"
rm -f "$POLYVIBE_CREATION_REPORT" "$calls"
/usr/bin/python3 "$repository/Scripts/ci/creation-sessions.py" 3 \
  <"$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  >"$data/sessions.json"
# PulseAudio does not run as root, which the container's user is; see speech-model-linux.sh.
sound="$data/sound"
mkdir "$sound"
id sound >/dev/null 2>&1 || useradd --system --create-home sound
head -c 256 /dev/urandom >"$sound/cookie"
chown -R sound "$sound"
chmod 755 "$data" "$sound"
chmod 644 "$sound/cookie"
runuser -u sound -- env HOME="$sound" XDG_CONFIG_HOME="$sound" XDG_RUNTIME_DIR="$sound" \
  pulseaudio -n --daemonize=no \
  --exit-idle-time=-1 --disallow-exit -L "module-null-sink sink_name=proof norewinds=1" \
  -L "module-native-protocol-unix socket=$sound/socket auth-cookie=$sound/cookie" \
  >"$output/pulse.log" 2>&1 &
pids+=($!)
export PULSE_SERVER="unix:$sound/socket" PULSE_COOKIE="$sound/cookie"
Xvfb :96 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
/usr/bin/python3 "$repository/Scripts/ci/notification-server.py" "$desktop" "$calls" \
  >"$output/server.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:96 >"$output/metacity.log" 2>&1 &
pids+=($!)
sleep 1
has_accessibility=no
dbus-send --session --print-reply --dest=org.a11y.Bus /org/a11y/bus org.a11y.Bus.GetAddress \
  >/dev/null 2>&1 && has_accessibility=yes
wanted=yes
[[ "$desktop" == kde ]] && wanted=no
[[ "$has_accessibility" == "$wanted" ]] || {
  echo "FAILED: the accessibility bus, wanted: $wanted, there: $has_accessibility"
  exit 1
}
echo "OK: the accessibility bus, there: $has_accessibility"
"$executable" >"$output/app.log" 2>&1 &
app=$!
pids+=("$app")

fail() {
  import -window root "$output/notifications-failed.png" || true
  cat "$POLYVIBE_CREATION_REPORT" "$output/app.log" "$calls" "$output/server.log" || true
  echo "FAILED: $1"
  exit 1
}
# Waits for `$2`, a Python expression over the application's report `r` and the service's calls `c`,
# thirty seconds at most.
expect() {
  for _ in $(seq 1 300); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
c = [json.loads(line) for line in open(sys.argv[2])]
shown = [x for x in c if "shown" in x]
badges = [x["badge"] for x in c if "badge" in x]
sys.exit(0 if eval(sys.argv[3]) else 1)' "$POLYVIBE_CREATION_REPORT" "$calls" "$2" 2>/dev/null; then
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
answer() {
  echo "$1" >"$calls.part"
  mv "$calls.part" "$calls.command"
}
create() {
  xdotool key ctrl+shift+n
  expect "a draft opens" "r['stage'] == 'draft' and r['promptFocused'] and not r['prompt']"
  ask "folder $project"
  xdotool type --delay 30 "$1"
  expect "$1 can be created" "r['prompt'] == '$1' and r['canCreate']"
  xdotool key Return
  expect "$1 runs" \
    "r['stage'] == 'none' and r['selected'] == '$1' and '$1' in r['running'] and '$1' in r['listening']"
}
leave() {
  xdotool windowactivate "$other"
  expect "another application is in front" "not r['active']"
}
record() {
  parec --device=proof.monitor --format=s16le --channels=1 --rate=22050 >"$output/$1.raw" &
  recorder=$!
  pids+=("$recorder")
  sleep 0.5
}
# The loudest sample recorded, and its pitch: the file imported is an A, 440 Hz.
heard() {
  kill "$recorder"
  /usr/bin/python3 - "$output/$1.raw" <<'PYTHON'
import array, sys
data = open(sys.argv[1], "rb").read()
samples = array.array("h", data[: len(data) // 2 * 2])
loud = [i for i, s in enumerate(samples) if abs(s) > 500]
if not loud: print(0, 0); sys.exit()
part = samples[loud[0] : loud[-1]]
crossings = sum(1 for a, b in zip(part, part[1:]) if (a < 0) != (b < 0))
print(max(map(abs, part)), round(crossings / 2 / (len(part) / 22050)))
PYTHON
}

expect "the sessions are shown, the service is there" "r['sessions'] == 3 and r['active'] and c"
create Background
create Front
xterm -geometry 100x30+0+0 -T Other -e sleep 900 >"$output/xterm.log" 2>&1 &
pids+=($!)
mapfile -t others < <(timeout 20 xdotool search --sync --onlyvisible --name '^Other$')
other=${others[0]:-}
[[ -n "$other" ]] || fail "the other application's window is not found"
pactl info >/dev/null || fail "PulseAudio did not start"

ask "announce Said aloud"
expect "an announcement is made, the application goes on" "r['announced'] == 'Said aloud'"
leave
ask "ask Background"
expect "a request in the background is announced" "'Background' in r['announced']"
expect "a request in the background is notified, with its answers" \
  "len(shown) == 1 and 'Background' in shown[0]['shown'] and set(shown[0]['actions']) == {'open', 'allow', 'refuse', 'openSession'}"
expect "the system's sound is played" "r['sounds'] == ['system']"
expect "the number is on the icon" "badges and badges[-1] == 1"
answer openSession
expect "its button opens the right session, in front" "r['selected'] == 'Background' and r['active']"
import -window root "$output/notifications-opened.png"

xdotool key ctrl+shift+p
expect "Open Quickly opens" "r['quickFocused']"
xdotool type --delay 30 Front
expect "the other session is found" "r['quickRows'][:1] == ['Front']"
xdotool key Return
expect "the other session is selected" "r['selected'] == 'Front' and r['cards'] == ['Background']"
ask "allow first"
expect "the request is answered, the number gone" "not r['cards'] and badges[-1] == 0"
leave
ask "import $repository/Packages/VibeManagerKit/Tests/VibeDesktopSpeechTests/Fixtures/tone.mp3"
expect "an MP3 is imported, and is the alert sound" "r['alertSound'].startswith('custom') and not r['soundProblem']"
expect "it is played once imported" "len(r['sounds']) == 2 and r['sounds'][1].endswith('.wav')"
sleep 2
record custom
ask "ask Background"
expect "the next request is notified" "len(shown) == 2"
expect "the user's sound is played" "len(r['sounds']) == 3 and r['sounds'][2] == r['sounds'][1]"
sleep 2
read -r peak pitch < <(heard custom)
echo "Heard: peak $peak, $pitch Hz"
[[ "$peak" -gt 1000 && "$pitch" -gt 425 && "$pitch" -lt 455 ]] || fail "the user's sound is not heard"
echo "OK: the user's sound is heard"

# The settings' pages (#508): the window keeps its size, and the application rests once it is
# drawn. A page too wide for it would shrink it to its title bar, laid out without end.
windows() { xdotool search --onlyvisible --pid "$app" 2>/dev/null | sort; }
ticks() { awk '{print $14 + $15}' "/proc/$app/stat"; }
windows >"$data/windows"
for page in requests sounds; do
  ask "page $page"
  expect "the settings show $page" "r['settings'] == '$page'"
  sleep 4
  before=$(ticks)
  sleep 4
  busy=$((($(ticks) - before) * 100 / 4 / $(getconf CLK_TCK)))
  settings=$(windows | comm -13 "$data/windows" - | tail -1)
  [[ -n "$settings" ]] || fail "the settings window is not found"
  eval "$(xdotool getwindowgeometry --shell "$settings" | grep -E '^(WIDTH|HEIGHT)=')"
  import -window root "$output/notifications-settings-$page.png"
  echo "Settings, $page: ${WIDTH}x$HEIGHT, $busy % of a processor"
  [[ "$HEIGHT" -gt 300 && "$busy" -lt 60 ]] || fail "the page $page does not fit its window"
done
# Closed as a person does: by the window manager, then opened again and closed by its cross. Not by
# `xdotool windowclose`, which destroys the window from outside, without asking: GTK ends there.
closed() {
  for _ in $(seq 1 50); do
    kill -0 "$app" 2>/dev/null || fail "the application ended ($1)"
    windows | grep -qx "$settings" || { sleep 1; kill -0 "$app" && echo "OK: $1"; return; }
    sleep 0.1
  done
  fail "$1"
}
xdotool windowactivate --sync "$settings" key alt+F4
closed "Alt+F4 closes the settings"
ask "page sounds"
for _ in $(seq 1 50); do
  settings=$(windows | comm -13 "$data/windows" - | tail -1)
  [[ -n "$settings" ]] && break
  sleep 0.1
done
[[ -n "$settings" ]] || fail "the settings do not open again"
xdotool windowactivate --sync "$settings"
sleep 2
place=$(xwininfo -id "$settings")
right=$(($(awk '/Absolute upper-left X/ {print $NF}' <<<"$place") + $(awk '/Width:/ {print $NF}' <<<"$place")))
top=$(awk '/Absolute upper-left Y/ {print $NF}' <<<"$place")
import -window root "$output/notifications-settings-cross.png"
echo "The settings' top right corner: $right, $top"
# The cross, inside the shadow GTK draws around its window.
xdotool mousemove $((right - 38)) $((top + 35)) click 1
closed "its cross closes the settings"
leave

answer open
expect "a click on the notification brings Polyvibe in front, on the request" \
  "r['active'] and r['cards'] == ['Background']"
ask "allow first"
expect "the request is answered" "not r['cards']"

leave
if [[ "$desktop" == kde ]]; then
  answer "inhibit on"
  expect "Do Not Disturb is on" "c[-1].get('did') == 'inhibit on'"
else
  gsettings set org.gnome.desktop.notifications show-banners false
  sleep 1
fi
ask "ask Background"
expect "a request is left to the desktop during Do Not Disturb" "len(shown) == 3"
sleep 2
expect "and nothing is heard" "len(r['sounds']) == 3"
answer allow
expect "Allow answers it, without coming in front" "not r['cards'] and not r['active']"

# A command that KDE would read as markup, hiding a part of it beside "Allow".
ask "content detail"
sleep 1
ask "askfor Background"
if [[ "$desktop" == kde ]]; then written='&lt;notes.txt; rm -rf project &gt;log'; else written='<notes.txt; rm -rf project >log'; fi
expect "a command is shown as it is written" "len(shown) == 4 and '$written' in shown[3]['body']"

answer "lock on"
expect "the session is locked" "c[-1].get('did') == 'lock on'"
answer allow
expect "Allow opens the session from the lock screen" \
  "r['active'] and r['selected'] == 'Background' and not r['composerReady']"
# The palette leaves out the request of the session on screen: seen from the other one.
xdotool key ctrl+shift+p
expect "Open Quickly opens again" "r['quickFocused']"
xdotool type --delay 30 Front
expect "the other session is found again" "r['quickRows'][:1] == ['Front']"
xdotool key Return
expect "and does not answer: the request waits" \
  "r['selected'] == 'Front' and r['cards'] == ['Background'] and not r['outcome']"

kill "$app"
wait "$app" || true
if grep -E '(Gtk|GLib|GLib-GIO|GLib-GObject|Gdk)-CRITICAL' "$output/app.log"; then
  echo "GTK complained: see above"
  exit 1
fi
