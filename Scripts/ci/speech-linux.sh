#!/bin/bash
# Dictation in the real window (#511) under Xvfb, with a recording in the microphone's place: the
# small model offered and downloaded for real, what was said inserted at the caret of the field,
# Piper downloaded from the settings and an answer read by it, without a sound,
# then, launched again, a microphone refused (`SpeechProof`). Each step is checked from the report
# and screenshotted.
#
# Usage: speech-linux.sh <Polyvibe executable> <output folder>
set -euo pipefail
if [[ -z "${SPEECH_IN_SESSION:-}" ]]; then
  SPEECH_IN_SESSION=1 exec dbus-run-session -- "$0" "$@"
fi
executable=$(realpath "$1")
mkdir -p "$2"
output=$(realpath "$2")
repository=$(realpath "$(dirname "$0")/../..")
data=$(mktemp -d)
app= display=
cleanup() {
  for pid in "$app" "$display"; do [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || true; done
  rm -rf "$data"
}
trap cleanup EXIT
mkdir "$data/work" "$data/transcripts"
export DISPLAY=:96 GDK_BACKEND=x11 VIBE_DATA_DIRECTORY="$data/data" VIBE_TERMINAL_HOST=off
export VIBE_ENABLE_MOCK_AGENT=only VIBE_MOCK_TRANSCRIPT_DIRECTORY="$data/transcripts"
# An agent that stays, and whose conversation is known without reading its output.
export VIBE_MOCK_AGENT_OPTIONS="--hold --session-id mock-speech"
export POLYVIBE_SPEECH_FOLDER="$data/work" POLYVIBE_SPEECH_REPORT="$output/report.json"
Xvfb :96 -screen 0 1400x900x24 >"$output/xvfb.log" 2>&1 &
display=$!
sleep 2

# Launches the application and waits for each step: six minutes at most, for the model's download.
run() {
  local name=$1 step
  shift
  rm -f "$POLYVIBE_SPEECH_REPORT"
  "$executable" >"$output/app-$name.log" 2>&1 &
  app=$!
  for step in "$@"; do
    for tries in $(seq 1 3600); do
      reached=$(/usr/bin/python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["step"])' \
        "$POLYVIBE_SPEECH_REPORT" 2>/dev/null || true)
      [[ "$reached" == "$step" ]] && break
      if [[ "$reached" == failed* ]] || ! kill -0 "$app" 2>/dev/null || [[ "$tries" == 3600 ]]; then
        import -window root "$output/speech-stuck.png" || true
        cat "$output/app-$name.log" "$POLYVIBE_SPEECH_REPORT" || true
        echo "Dictation did not reach the step $step"
        exit 1
      fi
      sleep 0.1
    done
    import -window root "$output/speech-$step.png"
    echo "OK: $step $(cat "$POLYVIBE_SPEECH_REPORT")"
  done
  kill "$app"
  wait "$app" 2>/dev/null || true
  app=
  if grep -E '(Gtk|GLib|GLib-GObject|Gdk)-CRITICAL' "$output/app-$name.log"; then
    echo "GTK complained: see above"
    exit 1
  fi
}

fixtures="$repository/Packages/VibeManagerKit/Tests/VibeDesktopSpeechTests/Fixtures"
POLYVIBE_SPEECH_RECORDING="$fixtures/french.wav" run dictation composer offer ready recording \
  inserted voice-offer voice-ready reading silent
POLYVIBE_SPEECH_RECORDING=denied run refused denied
