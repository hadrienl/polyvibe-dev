#!/bin/bash
# Polyvibe's window on Linux (#493), launched for real twice on the same data under a headless
# sway (Wayland), where an application cannot choose where its window goes:
#   1. the sessions a Mac wrote (VibePersistenceTests' fixture) are shown; the window is resized by
#      the compositor, then closed as a desktop closes it (xdg_toplevel.close);
#   2. launched again, the window opens at the size it was left at, and the selection the layout
#      kept is read back by the new process;
#   3. launched a third time, on a derived copy that brings the archived session back, its main
#      menu's shortcuts are typed for real (Ctrl+2, Ctrl+1, Alt+Shift+Down, Alt+Shift+Up) and change
#      the session selected, and F10 is pressed for a screenshot of the main menu; then
#      Polyvibe is launched a fourth time on the same data while it runs: that process hands its
#      launch to the first over the session bus and leaves, and the first one's window presents
#      itself (#436);
#   4. installed from the package into a home of its own and launched from there, its window's
#      Wayland app_id is its menu entry's name and StartupWMClass (#493).
# Each run writes what it shows to a report (`POLYVIBE_SHELL_REPORT`) and is screenshotted.
#
# Usage: shell-linux.sh <Polyvibe executable> <output folder>
set -u

if [[ -z "${SHELL_IN_SESSION:-}" ]]; then
  SHELL_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi

executable=$(realpath "$1")
output=$2
mkdir -p "$output"
output=$(realpath "$output")
repository=$(realpath "$(dirname "$(realpath "$0")")/../..")
status=0

data=$(mktemp -d)
cp "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  "$data/sessions.json"

export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-$(mktemp -d)}
chmod 700 "$XDG_RUNTIME_DIR"
cat >"$output/sway.conf" <<'CONF'
output HEADLESS-1 resolution 1600x1000 scale 1
default_border none
focus_on_window_activation focus
for_window [title="Polyvibe"] floating enable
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
echo "Wayland socket: $socket; sway IPC: $ipc"
swaymsg() { command swaymsg -s "$ipc" "$@"; }
# A keyboard on the seat for the whole run (#493), which a wtype reading a pipe nobody writes to
# is: the seat has no other one, and each wtype below would otherwise bring the seat's keyboard
# and take it away again. A window binds its keyboard only once the seat says it has one, a round
# trip later, by when the shortcut had been pressed, or the wtype already gone (Ctrl+1 or
# Alt+Shift+Down then did nothing, one run in two). With this one, each wtype's keys reach the
# window's keyboard after their keymap. Closing the pipe at the end ends it.
keyboard=$(mktemp -d)/keyboard
mkfifo "$keyboard"
WAYLAND_DISPLAY="$socket" wtype - <"$keyboard" >/dev/null 2>&1 &
exec 3>"$keyboard"

# Starts the window, and waits for its report to say the sessions are loaded. Sets `pid`.
launch() {
  local name=$1
  report="$output/report-$name.json"
  rm -f "$report"
  echo "== $name"
  env VIBE_DATA_DIRECTORY="$data" POLYVIBE_SHELL_REPORT="$report" WAYLAND_DISPLAY="$socket" \
    GDK_BACKEND=wayland "$executable" >"$output/run-$name.log" 2>&1 &
  pid=$!
  local waited=0
  until python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["loaded"] else 1)' \
    "$report" 2>/dev/null; do
    if ! kill -0 "$pid" 2>/dev/null || [[ "$waited" -ge 1200 ]]; then
      echo "No sessions loaded after $((waited / 10)) s."
      tail -n 40 "$output/run-$name.log"
      # Never left behind: the next launch would run beside it, on the same data.
      kill -9 "$pid" 2>/dev/null
      status=1
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
}

# Closes the window as a desktop does, and waits for the process to end.
close() {
  local name=$1
  swaymsg "[pid=$pid] kill" >/dev/null
  if ! timeout 30 tail --pid="$pid" -f /dev/null; then
    echo "Still running 30 s after its window was closed: stopped."
    kill -9 "$pid"
    status=1
  fi
  grep -v -e '^$' -e 'libEGL warning' "$output/run-$name.log" | tail -n 20
  cat "$output/report-$name.json" && echo
}

window_size() {
  swaymsg -t get_tree | python3 -c '
import json, sys
def find(node):
    if node.get("name") == "Polyvibe" and node.get("pid"):
        return node
    for child in node.get("nodes", []) + node.get("floating_nodes", []):
        found = find(child)
        if found:
            return found
window = find(json.load(sys.stdin))
print(json.dumps({"width": window["rect"]["width"], "height": window["rect"]["height"]} if window else None))'
}

check() {
  local description=$1 expression=$2
  if python3 -c "
import json
first = json.load(open('$output/report-first.json'))
second = json.load(open('$output/report-second.json')) if '$3' == 'both' else None
size = json.loads(open('$output/size-$4.json').read())
assert $expression" 2>"$output/check.err"; then
    echo "OK: $description"
  else
    echo "FAILED: $description"
    cat "$output/check.err"
    status=1
  fi
}

if launch first; then
  sleep 3
  swaymsg '[title="Polyvibe"] resize set width 900 px height 640 px' >/dev/null
  sleep 2
  window_size >"$output/size-first.json"
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-first.png" || echo "No screenshot."
  close first
  check "the sessions a Mac wrote are shown" \
    '"Persistance hors Mac — données, droits, secrets 🗝️" in first["sessions"]' one first
  check "a session is selected" 'first["selected"] is not None' one first
  check "closing the window stops the models before the process ends" 'first["shutDown"]' one first
  check "the size the window was left at is kept" \
    'abs(first["savedFrame"]["width"] - 900) <= 40 and abs(first["savedFrame"]["height"] - 640) <= 40' \
    one first
fi

if launch second; then
  sleep 3
  window_size >"$output/size-second.json"
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-second.png" || echo "No screenshot."
  close second
  check "closing it again stops the models again" 'second["shutDown"]' both second
  check "the kept size is read back at the next launch" \
    'second["restoredFrame"] == first["savedFrame"]' both second
  check "the window opens at the kept size" \
    'abs(size["width"] - first["savedFrame"]["width"]) <= 40 and abs(size["height"] - first["savedFrame"]["height"]) <= 40' \
    both second
  check "the selection the layout kept is read back by the next process" \
    'second["storedSelectionAtLaunch"] == first["selected"]' both second
  check "the same session is selected again" 'second["selected"] == first["selected"]' both second
fi

# The fixture shows one session, the other archived: for the shortcuts that go from one to the
# other, a derived copy brings it back, as Unarchive would (`shell-unarchive.py`).
python3 "$repository/Scripts/ci/shell-unarchive.py" <"$data/sessions.json" >"$data/sessions.derived.json" &&
  mv "$data/sessions.derived.json" "$data/sessions.json"
if launch running; then
  first_pid=$pid
  sleep 2
  # Two sessions shown: Ctrl+2 and Ctrl+1 select each, Alt+Shift+Down and Alt+Shift+Up go from
  # one to the next and back, as the report of the selection says.
  report_field() {
    python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(v[int(sys.argv[3])] if len(sys.argv) > 3 else v)' \
      "$output/report-running.json" "$@"
  }
  keys() {
    WAYLAND_DISPLAY="$socket" wtype "$@"
  }
  # Types the shortcut, then waits for the selection it should give, ten seconds at most: a
  # runner that stalls makes it slower, not wrong. Each one moves the selection, so that none is
  # met before its keys arrive.
  shortcut() {
    local expected=$1 selected=""
    shift
    keys "$@"
    for _ in $(seq 1 100); do
      selected=$(report_field selected 2>/dev/null)
      [[ "$selected" == "$expected" ]] && break
      sleep 0.1
    done
    echo "$selected"
  }
  # The report lists the sessions in the sidebar's order, the one Ctrl+1…9 number.
  shown_first=$(report_field sessions 0)
  shown_second=$(report_field sessions 1 2>/dev/null)
  start=$(report_field selected 2>/dev/null)
  second=$(shortcut "$shown_second" -M ctrl -k 2 -m ctrl)
  first=$(shortcut "$shown_first" -M ctrl -k 1 -m ctrl)
  next=$(shortcut "$shown_second" -M alt -M shift -k Down -m shift -m alt)
  previous=$(shortcut "$shown_first" -M alt -M shift -k Up -m shift -m alt)
  echo "Shown: $shown_first, $shown_second; Ctrl+2: $second; Ctrl+1: $first;" \
    "Alt+Shift+Down: $next; Alt+Shift+Up: $previous"
  expect() {
    if [[ "$2" == "$3" && -n "$2" ]]; then echo "OK: $1"; else echo "FAILED: $1"; status=1; fi
  }
  expect "two sessions are shown" "$([[ -n "$shown_second" ]] && echo yes)" yes
  expect "the first session shown is selected at first" "$start" "$shown_first"
  expect "Ctrl+2 selects the second session shown" "$second" "$shown_second"
  expect "Ctrl+1 selects the first session shown" "$first" "$shown_first"
  expect "Alt+Shift+Down selects the next" "$next" "$shown_second"
  expect "Alt+Shift+Up selects the previous" "$previous" "$shown_first"
  keys -k F10
  sleep 1
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-menus.png" || echo "No screenshot."
  keys -k Escape
  echo "== again"
  env VIBE_DATA_DIRECTORY="$data" WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland \
    timeout 30 "$executable" >"$output/run-again.log" 2>&1
  again=$?
  sleep 2
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-again.png" || echo "No screenshot."
  windows=$(swaymsg -t get_tree | grep -c '"name": "Polyvibe"')
  if [[ "$again" -eq 0 ]]; then echo "OK: a launch on the same data leaves at once, without an error"
  else echo "FAILED: a launch on the same data leaves at once, without an error (exit $again)"; status=1; fi
  if kill -0 "$first_pid" 2>/dev/null; then echo "OK: the first process still runs"
  else echo "FAILED: the first process still runs"; status=1; fi
  if [[ "$windows" -eq 1 ]]; then echo "OK: one window only"
  else echo "FAILED: one window only ($windows)"; status=1; fi
  if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["activations"] >= 1 else 1)' \
    "$output/report-running.json"; then
    echo "OK: the launch reached the window already open"
  else
    echo "FAILED: the launch reached the window already open"; status=1
  fi
  # A copy on a folder of its own runs beside the first, as on the Mac (one application per data
  # folder): it has an identifier of its own on the bus, and opens its own window.
  other=$(mktemp -d)
  saved_data=$data
  data=$other
  if launch other; then
    sleep 2
    windows=$(swaymsg -t get_tree | grep -c '"name": "Polyvibe"')
    if [[ "$windows" -eq 2 ]]; then echo "OK: a copy on another data folder opens its own window"
    else echo "FAILED: a copy on another data folder opens its own window ($windows)"; status=1; fi
    close other
  else
    echo "FAILED: a copy on another data folder opens its own window"
  fi
  data=$saved_data
  rm -rf "$other"
  if kill -0 "$first_pid" 2>/dev/null; then echo "OK: the first process still runs beside it"
  else echo "FAILED: the first process still runs beside it"; status=1; fi
  # Tiled on a screen narrower than its content (#848): GTK keeps the least size, the compositor cuts
  # what goes past the tile, and the processor settles, which is what this checks.
  swaymsg "[pid=$first_pid] floating disable" >/dev/null
  swaymsg 'output HEADLESS-1 resolution 640x600' >/dev/null
  sleep 3
  start=$(cut -d ' ' -f 14,15 "/proc/$first_pid/stat" | tr ' ' '+')
  sleep 3
  end=$(cut -d ' ' -f 14,15 "/proc/$first_pid/stat" | tr ' ' '+')
  used=$(((($end) - ($start)) * 100 / $(getconf CLK_TCK) / 3))
  tiled=$(window_size)
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-tiled.png" || echo "No screenshot."
  if [[ "$used" -lt 30 && "$tiled" == '{"width": 640, "height": 600}' ]]; then
    echo "OK: a window tiled too narrow settles ($tiled, $used % of a processor)"
  else echo "FAILED: a window tiled too narrow settles ($tiled, $used % of a processor)"; status=1; fi
  swaymsg 'output HEADLESS-1 resolution 1600x1000' >/dev/null
  sleep 1
  pid=$first_pid
  close running
fi

# 4. Installed as a user installs it, from the package (`install.sh`), into a home of its own, and
# launched from there on its own data: its menu entry and its icon are where GNOME and KDE look,
# and its window's identifier (Wayland's app_id) is the entry's name and StartupWMClass — what
# makes the dock show the entry's icon for the open window.
package=$(dirname "$executable")
if [[ -x "$package/install.sh" ]]; then
  echo "== installed"
  home=$(mktemp -d)
  # An array, not a function: a function sent to the background runs in a shell of its own, whose
  # pid `$!` would give, and `close` would look for its window; `env` becomes the program.
  in_home=(env -u XDG_DATA_HOME -u XDG_CONFIG_HOME -u VIBE_DATA_DIRECTORY HOME="$home")
  in_home() { "${in_home[@]}" "$@"; }
  in_home "$package/install.sh"
  entry="$home/.local/share/applications/com.hadrienl.VibeManager.desktop"
  installed="$home/.local/lib/polyvibe/Polyvibe"
  if [[ -f "$entry" ]] && desktop-file-validate "$entry"; then
    echo "OK: the menu entry is installed, and valid"
  else echo "FAILED: the menu entry is installed, and valid"; status=1; fi
  if grep -qx "Exec=\"$installed\"" "$entry" && grep -qx 'StartupWMClass=com.hadrienl.VibeManager' "$entry"; then
    echo "OK: the entry starts the installed program, and names its windows' class"
  else echo "FAILED: the entry starts the installed program, and names its windows' class"; status=1; fi
  icons="$home/.local/share/icons/hicolor"
  if [[ -f "$icons/scalable/apps/com.hadrienl.VibeManager.svg" &&
    -f "$icons/48x48/apps/com.hadrienl.VibeManager.png" &&
    -f "$icons/256x256/apps/com.hadrienl.VibeManager.png" ]]; then
    echo "OK: the icon is in the hicolor theme"
  else echo "FAILED: the icon is in the hicolor theme"; status=1; fi
  report="$output/report-installed.json"
  "${in_home[@]}" POLYVIBE_SHELL_REPORT="$report" WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland \
    "$installed" >"$output/run-installed.log" 2>&1 &
  pid=$!
  app_id=""
  for _ in $(seq 1 600); do
    app_id=$(swaymsg -t get_tree | python3 -c '
import json, sys
def find(node):
    if node.get("name") == "Polyvibe" and node.get("pid"):
        return node
    for child in node.get("nodes", []) + node.get("floating_nodes", []):
        found = find(child)
        if found:
            return found
window = find(json.load(sys.stdin))
print(window.get("app_id") or "" if window else "")')
    [[ -n "$app_id" ]] && break
    sleep 0.1
  done
  WAYLAND_DISPLAY="$socket" grim "$output/screenshot-installed.png" || echo "No screenshot."
  echo "Window's app_id: $app_id"
  if [[ "$app_id" == com.hadrienl.VibeManager ]]; then
    echo "OK: the installed program's window is the entry's (app_id = StartupWMClass)"
  else echo "FAILED: the installed program's window is the entry's (app_id = StartupWMClass)"; status=1; fi
  if kill -0 "$pid" 2>/dev/null; then close installed
  else echo "FAILED: the installed program still runs until its window is closed"; status=1; fi
  in_home "$package/install.sh" --uninstall
  if [[ ! -e "$entry" && ! -e "$installed" ]]; then echo "OK: --uninstall removes it"
  else echo "FAILED: --uninstall removes it"; status=1; fi
  rm -rf "$home"
fi

exec 3>&-
rm -rf "$(dirname "$keyboard")"
kill "$sway"
rm -rf "$data"
exit "$status"
