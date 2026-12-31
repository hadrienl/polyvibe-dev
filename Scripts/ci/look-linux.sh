#!/bin/bash
# What the windows look like (#881), in GNOME's light and dark: the main window without a session,
# then with some, pages of the settings, then an open session's terminals, notes and web view (#896,
# `LookProof`). Screenshots for a person to judge, not a check of what
# they show; it fails when a window does not come.
#
# Usage: look-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${LOOK_IN_SESSION:-}" ]]; then
  LOOK_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
work=$(mktemp -d)
app= pids=()
cleanup() {
  for pid in "$app" "${pids[@]}"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT
export DISPLAY=:94 GDK_BACKEND=x11 VIBE_TERMINAL_HOST=off VIBE_ENABLE_MOCK_AGENT=only
# GNOME's font, as on its desktop.
export XDG_CONFIG_HOME="$work/config"
mkdir -p "$XDG_CONFIG_HOME/gtk-4.0"
printf '[Settings]\ngtk-font-name=Cantarell 11\ngtk-icon-theme-name=Adwaita\n' \
  >"$XDG_CONFIG_HOME/gtk-4.0/settings.ini"
echo light >"$work/mode"
/usr/bin/python3 "$repository/Scripts/ci/settings-portal.py" "$work/mode" >"$output/portal.log" 2>&1 &
pids+=($!)
Xvfb :94 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:94 >"$output/metacity.log" 2>&1 &
pids+=($!)

fail() {
  import -window root "$output/failed.png"
  # What the stand-in agents reported: whether a request was ever asked (#915).
  local log
  for log in "$work"/requests-*/AgentActivity/*.log; do
    [[ -f "$log" ]] || continue
    cp "$log" "$output/agent-$(basename "${log%/AgentActivity/*}")-$(basename "$log")" || true
  done
  tail -40 "$output/app.log" "$output"/app-session-*.log "$output"/app-requests-*.log 2>/dev/null || true
  echo "FAILED: $1"
  exit 1
}
expect() {
  for _ in $(seq 1 300); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_CREATION_REPORT" "$1" 2>/dev/null; then return; fi
    kill -0 "$app" 2>/dev/null || fail "the application ended ($1)"
    sleep 0.2
  done
  fail "$1"
}
# shot <name> <title>: the window of that title, alone.
shot() {
  local window=
  for _ in $(seq 1 100); do
    window=$(xdotool search --onlyvisible --name "$2" | tail -1 || true)
    [[ -z "$window" ]] || break
    sleep 0.2
  done
  sleep 2
  [[ -n "$window" ]] || fail "no window called $2"
  import -window "$window" "$output/linux-$1.png"
  echo "OK: $1"
}
ask() {
  printf '%s\n' "$1" >"$POLYVIBE_CREATION_REPORT.part"
  mv "$POLYVIBE_CREATION_REPORT.part" "$POLYVIBE_CREATION_REPORT.command"
}
# An open session, its agent the stand-in of the terminals' proof, its pages served on this machine.
session_screens() {
  local mode=$1 data="$work/session-$1"
  mkdir -p "$data/project/.claude/worktrees/feat-488" "$work/home"
  sed -E -e "s#/Users/someone/Projects/polyvibe#$data/project#g" \
    -e 's#("providerID" *: *)"claude"#\1"claude-code"#' \
    "$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
    >"$data/sessions.json"
  export POLYVIBE_CREATION_REPORT="$work/report-session-$mode.json"
  # The container has neither the user namespaces WebKit's sandbox needs nor a GPU, as in web-linux.sh.
  env -u VIBE_ENABLE_MOCK_AGENT VIBE_DATA_DIRECTORY="$data" HOME="$work/home" SHELL=/bin/bash \
    PATH="$repository/Scripts/ci/terminals-agent:$PATH" \
    WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 WEBKIT_DISABLE_DMABUF_RENDERER=1 \
    POLYVIBE_WEB_MOCK_DEVICES=1 "$executable" >"$output/app-session-$mode.log" 2>&1 &
  app=$!
  expect "r['active'] and r['sessions'] > 0"
  local screen
  for screen in block session archived archivedLeft agent drawer ended usage quotas notes notesWindow \
    webEmpty web webQuestion webTrace; do
    ask "screen $screen"
    expect "r['screen'] == '$screen' or r['screenProblem'] == '$screen'"
    sleep 2
    import -window root "$output/linux-screen-$screen-$mode.png"
    expect "r['screen'] == '$screen'"
    echo "OK: screen $screen, $mode"
  done
  ask "size 900x760"
  sleep 3
  import -window root "$output/linux-screen-webTurn-$mode.png"
  # Read after the picture: the application is still there to answer.
  rm -f "$POLYVIBE_CREATION_REPORT"
  expect "r['webInTurn']"
  kill "$app" && wait "$app" 2>/dev/null || true
  app=
}
# What the agents ask (#896): in the sidebar, in the conversation, in the floating panel; then a
# question of the window's.
# With a language, the header bar with the most in it alone: a request that waits, the sidebar folded
# (#922), in a narrow window.
request_screens() {
  local mode=$1 language=${2:-} screen spoken=()
  local screens=(palette paletteFolded)
  if [[ -n "$language" ]]; then
    spoken=(LANGUAGE="$language" LC_ALL=C.UTF-8)
  else
    screens+=(request question panel panelQuestion menu dialog)
  fi
  mkdir "$work/requests-$mode"
  export POLYVIBE_CREATION_REPORT="$work/report-requests-$mode.json"
  # Held: an agent that ends asks nothing.
  env "${spoken[@]}" VIBE_MOCK_BEHAVIOUR=--hold VIBE_DATA_DIRECTORY="$work/requests-$mode" "$executable" >"$output/app-requests-$mode.log" 2>&1 &
  app=$!
  expect "r['active'] and r['sessions'] == 0"
  for screen in "${screens[@]}"; do
    ask "screen $screen"
    expect "r['screen'] == '$screen' or r['screenProblem'] == '$screen'"
    sleep 2
    import -window root "$output/linux-requests-$screen-$mode.png"
    expect "r['screen'] == '$screen'"
    echo "OK: requests $screen, $mode"
  done
  if [[ -n "$language" ]]; then
    ask "size 760x640"
    expect "r['windowWidth'] <= 893 and r['requestsButton'] and r['requestsButtonPoint']"
    shot "narrow-request-$language" Polyvibe
  fi
  kill "$app" && wait "$app" 2>/dev/null || true
  app=
}
# The header bar in a narrow window, 760 points or the least GTK gives it, in Ukrainian, a long
# language: the web view's button (#918) is in it.
long_language() {
  export VIBE_DATA_DIRECTORY="$work/data-light-6" POLYVIBE_CREATION_REPORT="$work/report-narrow-uk.json"
  LANGUAGE=uk LC_ALL=C.UTF-8 "$executable" >"$output/app.log" 2>&1 &
  app=$!
  expect "r['sessions'] == 6 and r['active']"
  ask "select Session 5"
  expect "r['webButton'] and 'Web View' not in r['webButton']"
  ask "size 760x640"
  expect "r['windowWidth'] <= 893"
  shot narrow-uk Polyvibe
  kill "$app" && wait "$app" 2>/dev/null || true
  app=
}
# GNOME's fractional scales, which X11 does not have: under sway, on Wayland (#896).
scales() {
  local runtime socket ipc sway percent
  runtime="$work/runtime"
  mkdir -m 700 "$runtime"
  printf '%s\n' 'output HEADLESS-1 resolution 2600x1600 scale 1.25' 'default_border none' \
    'for_window [title=".*"] floating enable' >"$work/sway.conf"
  env -u DISPLAY -u WAYLAND_DISPLAY XDG_RUNTIME_DIR="$runtime" WLR_BACKENDS=headless \
    WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway -c "$work/sway.conf" >"$output/sway.log" 2>&1 &
  sway=$!
  pids+=("$sway")
  for _ in $(seq 1 50); do
    socket=$(find "$runtime" -name 'wayland-?' -printf '%f')
    ipc=$(find "$runtime" -name 'sway-ipc.*.sock')
    [[ -z "$socket" || -z "$ipc" ]] || break
    sleep 0.2
  done
  [[ -n "$socket" && -n "$ipc" ]] || fail "sway did not start"
  export VIBE_DATA_DIRECTORY="$work/data-light-6" POLYVIBE_CREATION_REPORT="$work/report-scales.json"
  env -u DISPLAY XDG_RUNTIME_DIR="$runtime" WAYLAND_DISPLAY="$socket" GDK_BACKEND=wayland \
    "$executable" >"$output/app-scales.log" 2>&1 &
  app=$!
  expect "r['sessions'] == 6"
  ask "sample 8"
  for percent in 125 150; do
    swaymsg -s "$ipc" output HEADLESS-1 scale "${percent:0:1}.${percent:1}" >/dev/null
    sleep 3
    XDG_RUNTIME_DIR="$runtime" WAYLAND_DISPLAY="$socket" grim "$output/linux-scale-$percent.png"
    echo "OK: scale-$percent"
  done
  ask "page conversation"
  expect "r['settings'] == 'conversation'"
  sleep 2
  XDG_RUNTIME_DIR="$runtime" WAYLAND_DISPLAY="$socket" grim "$output/linux-scale-150-settings.png"
  echo "OK: scale-150-settings"
  kill "$app" && wait "$app" 2>/dev/null || true
  app=
  kill "$sway" && wait "$sway" 2>/dev/null || true
}
/usr/bin/python3 "$repository/Scripts/ci/web-pages.py" 8506 8507 2>"$output/pages.log" &
pids+=($!)
for mode in light dark; do
  echo "$mode" >"$work/mode"
  for sessions in 0 6; do
    export VIBE_DATA_DIRECTORY="$work/data-$mode-$sessions"
    export POLYVIBE_CREATION_REPORT="$work/report-$mode-$sessions.json"
    mkdir "$VIBE_DATA_DIRECTORY"
    if [[ "$sessions" != 0 ]]; then
      /usr/bin/python3 "$repository/Scripts/ci/creation-sessions.py" "$sessions" 3 \
        <"$repository/Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
        >"$VIBE_DATA_DIRECTORY/sessions.json"
    fi
    "$executable" >"$output/app.log" 2>&1 &
    app=$!
    expect "r['sessions'] == $sessions and r['active']"
    if [[ "$sessions" == 0 ]]; then
      shot "main-empty-$mode" Polyvibe
    else
      sleep 2
      import -window root "$output/linux-main-sessions-$mode.png"
      # The screens #881 has not redrawn yet: they must read on its surfaces.
      ask "sample 8"
      sleep 2
      import -window root "$output/linux-conversation-$mode.png"
      window=$(xdotool search --onlyvisible --name Polyvibe | tail -1)
      read -r width height < <(xdotool getwindowgeometry --shell "$window" |
        awk -F= '/^WIDTH/ { w = $2 } /^HEIGHT/ { h = $2 } END { print w, h }')
      xdotool windowsize "$window" 860 600
      shot "main-small-$mode" Polyvibe
      xdotool windowsize "$window" "$width" "$height"
      sleep 1
      xdotool key alt+shift+0
      expect "not r['sidebarShown']"
      sleep 1
      import -window root "$output/linux-main-folded-$mode.png"
      xdotool key alt+shift+0
      expect "r['sidebarShown']"
      xdotool key ctrl+shift+n
      expect "r['stage'] == 'draft'"
      sleep 1
      import -window root "$output/linux-draft-$mode.png"
      xdotool key ctrl+shift+p
      expect "r['stage'] == 'quickOpen'"
      sleep 1
      import -window root "$output/linux-other-quick-open-$mode.png"
      xdotool key Escape
      ask "page conversation"
      expect "r['settings'] == 'conversation'"
      shot "settings-conversation-$mode" '^Settings$'
      # The panel that makes a theme, its description on two lines (#887), then empty.
      ask "workshop A forest at night: moss greens, quiet, easy on the eyes.|Darker code, and an amber accent for the links and the buttons, so that the page stays calm."
      expect "r['themePrompt'].startswith('A forest')"
      shot "settings-theme-$mode" '^Settings$'
      ask "workshop |"
      expect "not r['themePrompt'].strip()"
      shot "settings-theme-empty-$mode" '^Settings$'
      ask "settings 0"
      expect "r['settings'] == ''"
      shot "settings-general-$mode" '^Settings$'
      pages=$(/usr/bin/python3 -c 'import json, sys
print(json.load(open(sys.argv[1]))["settingsPages"])' "$POLYVIBE_CREATION_REPORT")
      for ((page = 2; page < pages; page++)); do
        ask "settings $page"
        sleep 1
        shot "other-settings-$(printf %02d "$page")-$mode" '^Settings$'
      done
    fi
    kill "$app" && wait "$app" 2>/dev/null || true
    app=
  done
  if [[ "$mode" == light ]]; then
    long_language
    request_screens uk uk
    scales
  fi
  session_screens "$mode"
  request_screens "$mode"
done
