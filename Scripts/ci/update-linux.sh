#!/bin/bash
# An update of the AppImage from the application itself (#515), under Xvfb, in a home of its own, from
# a feed on this machine signed with a key made here and thrown away:
#   1. nothing is offered while there is nothing newer;
#   2. an archive changed after its signature is refused, and so is a version signed with another key:
#      the AppImage is the same, and nothing is left beside it;
#   3. the next version is downloaded, the agent that runs is told of before anything stops, then
#      Polyvibe is replaced and opened again, and finds that agent, in the same terminal host;
#   4. an AppImage its user cannot replace offers the page of the version instead.
#
# Usage: update-linux.sh <package folder> <output folder>
set -euo pipefail
if [[ -z "${UPDATE_IN_SESSION:-}" ]]; then
  UPDATE_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
repository=$(realpath "$(dirname "$0")/../..")
package=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
work=$(mktemp -d)
pids=()
host=
cleanup() {
  for pid in "${pids[@]}" $host $(pid_of_report); do kill "$pid" 2>/dev/null || true; done
  chmod -R u+w "$work"
  rm -rf "$work"
}
pid_of_report() { value pid 2>/dev/null || true; }
trap cleanup EXIT
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND"' ERR

# The two versions, and what signs them.
port=8765
address="http://127.0.0.1:$port"
served="$work/served"
mkdir -p "$served/good" "$served/altered" "$work/items"
"$repository/Scripts/sign-desktop-update.py" keys "$work/key"
"$repository/Scripts/sign-desktop-update.py" keys "$work/other-key"
POLYVIBE_UPDATE_PUBLIC_KEY=$(cat "$work/key/public-key.txt")
export POLYVIBE_UPDATE_PUBLIC_KEY POLYVIBE_UPDATE_FEED="$address/appcast-linux.json"
make_image() {
  local version=$1 build=$2 file=$3
  cp -R "$package" "$work/package-$version"
  "$repository/Scripts/linux/properties.sh" "$work/package-$version" "$version" "$build"
  "$repository/Scripts/linux/appimage.sh" "$work/package-$version" "$file" \
    >"$output/appimage-$version.log" 2>&1
}
make_image 0.9.0 1 "$work/previous.AppImage" &
first=$!
make_image 99.0.0 2.1 "$served/good/Polyvibe-linux-x86_64.AppImage"
wait "$first"
sign() {
  DESKTOP_UPDATE_ED_PRIVATE_KEY=$(cat "$work/$1/private-key.txt") \
    POLYVIBE_UPDATE_PUBLIC_KEY=$(cat "$work/$1/public-key.txt") \
    "$repository/Scripts/sign-desktop-update.py" sign linux-x86_64 \
    "$served/good/Polyvibe-linux-x86_64.AppImage" 99.0.0 2.1 "$work/items/$1"
}
item=$(sign key)
forged=$(sign other-key)
# The same length, a few bytes changed in its middle.
cp "$served/good/Polyvibe-linux-x86_64.AppImage" "$served/altered/"
printf 'altered' | dd of="$served/altered/Polyvibe-linux-x86_64.AppImage" bs=1 seek=5000000 conv=notrunc status=none
# The feed served from now on: the address of its archive, then its item, or nothing.
feed() {
  local archives=$1 item=${2:-/dev/null}
  (cd "$served" && /usr/bin/python3 "$repository/Scripts/ci/update-feed.py" "$archives" <"$item")
}
feed "$address"
(cd "$served" && exec /usr/bin/python3 "$repository/Scripts/ci/update-server.py" "$port") \
  >"$output/server.log" 2>&1 &
pids+=($!)

export HOME="$work/home" DISPLAY=:93 GDK_BACKEND=x11 VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_BEHAVIOUR=--hold
unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME VIBE_DATA_DIRECTORY VIBE_TERMINAL_HOST VIBE_UPDATES
export POLYVIBE_UPDATE_REPORT="$output/report.json"
rm -f "$POLYVIBE_UPDATE_REPORT" "$POLYVIBE_UPDATE_REPORT.command"
mkdir -p "$HOME/My apps" "$HOME/project"
image="$HOME/My apps/Polyvibe.AppImage"
cp "$work/previous.AppImage" "$image"
Xvfb :93 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
metacity --display=:93 >"$output/metacity.log" 2>&1 &
pids+=($!)
sleep 1

shot() { import -window root "$output/update-$1.png" || true; }
value() {
  /usr/bin/python3 -c 'import json, sys
print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$POLYVIBE_UPDATE_REPORT" "$1"
}
# Waits for the report to say `$2`, a Python expression over `r`, `$3` seconds at most.
expect() {
  for _ in $(seq 1 $((${3:-30} * 10))); do
    if /usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if eval(sys.argv[2]) else 1)' "$POLYVIBE_UPDATE_REPORT" "$2" 2>/dev/null; then
      echo "OK: $1"
      return
    fi
    sleep 0.1
  done
  shot failed
  cat "$POLYVIBE_UPDATE_REPORT" || true
  tail -n 40 "$output"/app*.log "$output/server.log"
  echo "FAILED: $1"
  exit 1
}
ask() {
  echo "$1" >"$POLYVIBE_UPDATE_REPORT.part"
  mv "$POLYVIBE_UPDATE_REPORT.part" "$POLYVIBE_UPDATE_REPORT.command"
}
is_as_before() {
  cmp "$image" "$work/previous.AppImage"
  [[ -z "$(find "$HOME/My apps" -name '.polyvibe-update-*')" ]]
}

"$image" >"$output/app.log" 2>&1 &
pids+=($!)
expect "the previous version opens, and can be updated" \
  "r['version'] == '0.9.0' and r['updates'] == 'available' and r['reach'] == 'full'" 60
previous=$(value pid)
ask "agent $HOME/project"
expect "an agent runs in the terminal host" "r['running'] == ['Kept'] and r['hosted'] == 1" 60
host=$(pgrep -f -- --terminal-host | head -1)
# Past the check it makes by itself, five seconds after its start.
sleep 6

# 1.
ask check
expect "nothing newer: it says so" "'update-none' in r['question'] and r['isOpen']"
ask "answer 0"
expect "answered" "not r['question']"

# 2.
feed "$address/altered" "$item"
ask check
expect "the next version is offered, before anything is downloaded" \
  "'update-found' in r['question'] and '99.0.0' in r['title'] and r['isOpen']"
sleep 1
shot found
ask "answer 0"
expect "an archive changed after its signature is refused" "'update-refused' in r['question']" 60
sleep 1
shot refused
is_as_before
ask "answer 0"
expect "answered" "not r['question'] and not r['ready']"
feed "$address/good" "$forged"
ask check
expect "a version signed with another key is refused" "'update-refused' in r['question']"
is_as_before
ask "answer 0"
expect "answered, the agent still there" "not r['question'] and r['running'] == ['Kept']"
echo "OK: the AppImage is as it was"

# 3.
feed "$address/good" "$item"
ask check
expect "the signed version is offered" "'update-found' in r['question']"
ask "answer 0"
expect "the running agent is told of before the update" \
  "'update-relaunch' in r['question'] and r['isOpen'] and r['running'] == ['Kept'] and r['pid'] == $previous" 60
sleep 1
shot relaunch
cmp "$image" "$work/previous.AppImage"
ask "answer 0"
expect "the next version opens by itself" \
  "r['version'] == '99.0.0' and r['pid'] != $previous" 90
expect "it has taken the agent back" "r['running'] == ['Kept'] and r['hosted'] == 1" 60
sleep 1
shot next
cmp "$image" "$served/good/Polyvibe-linux-x86_64.AppImage"
[[ -z "$(find "$HOME/My apps" -name '.polyvibe-update-*')" ]]
[[ "$(pgrep -f -- --terminal-host | head -1)" == "$host" ]]
echo "OK: the AppImage is the next version, and the terminal host the same process"

# 4.
kill "$(value pid)"
kill "$host" 2>/dev/null || true
sleep 2
rm -f "$POLYVIBE_UPDATE_REPORT"
export HOME="$work/other"
mkdir -p "$HOME" "$work/opt"
cp "$work/previous.AppImage" "$work/opt/Polyvibe.AppImage"
chmod 555 "$work/opt/Polyvibe.AppImage" "$work/opt"
"$work/opt/Polyvibe.AppImage" >"$output/app-opt.log" 2>&1 &
pids+=($!)
expect "an AppImage its user cannot replace knows it" \
  "r['version'] == '0.9.0' and r['updates'] == 'available' and r['reach'] == 'notice'" 60
sleep 6
# It may have been said already: the version is there from the start.
expect "it says that there is a newer one, by itself" "'update-found' in r['question']"
shot notice
/usr/bin/python3 -c 'import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if "Page" in r["answers"][0] else str(r["answers"]))' "$POLYVIBE_UPDATE_REPORT"
echo "OK: and offers its page"
