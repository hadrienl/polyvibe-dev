#!/bin/bash
# A question with answers as long as those before an update, in the 17 languages, in the real window
# under Xvfb (#849): each answer must be whole in its button, in a dialog a small screen has room for
# (`QuestionsProof`); then the refusal of a conversation open in another program (#943). Each is
# screenshotted.
#
# Usage: questions-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${QUESTIONS_IN_SESSION:-}" ]]; then
  QUESTIONS_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
scripts=$(realpath "$(dirname "$0")")
data=$(mktemp -d)
app='' display=''
cleanup() {
  for pid in "$app" "$display"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
# The sessions a Mac wrote, as in the other proofs of the window.
cp "$scripts/../../Packages/VibeManagerKit/Tests/VibePersistenceTests/Fixtures/mac-sessions.json" \
  "$data/sessions.json"
export DISPLAY=:95 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data" VIBE_TERMINAL_HOST=off
export POLYVIBE_QUESTIONS="$scripts/questions.json" POLYVIBE_QUESTIONS_REPORT="$output/report.json"
rm -f "$POLYVIBE_QUESTIONS_REPORT"
Xvfb :95 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2
"$executable" >"$output/app.log" 2>&1 &
app=$!
mapfile -t names < <(/usr/bin/python3 -c \
  'import json, sys; [print(q["language"]) for q in json.load(open(sys.argv[1], encoding="utf-8"))]' \
  "$POLYVIBE_QUESTIONS")
failures=0
for place in "${!names[@]}"; do
  shown=0
  for _ in $(seq 1 300); do
    if /usr/bin/python3 -c \
      'import json, sys; sys.exit(len(json.load(open(sys.argv[1]))["readings"]) <= int(sys.argv[2]))' \
      "$POLYVIBE_QUESTIONS_REPORT" "$place" 2>/dev/null; then shown=1; break; fi
    kill -0 "$app" || { cat "$output/app.log"; echo "The application ended at ${names[$place]}"; exit 1; }
    sleep 0.1
  done
  import -window root "$output/question-${names[$place]}.png"
  if [[ "$shown" != 1 ]]; then
    cat "$output/app.log"
    echo "The question in ${names[$place]} was not shown"
    exit 1
  fi
  /usr/bin/python3 "$scripts/questions-check.py" "$place" linux \
    <"$POLYVIBE_QUESTIONS_REPORT" || failures=$((failures + 1))
done
if [[ "$failures" != 0 ]]; then
  echo "$failures question(s) with an answer that cannot be read"
  exit 1
fi
if ! timeout 30 tail --pid="$app" -f /dev/null; then
  echo "Still running after Quit"
  exit 1
fi
wait "$app" || { code=$?; app=; cat "$output/app.log"; echo "Quit ended with the status $code"; exit 1; }
app=
echo "OK: quit"
