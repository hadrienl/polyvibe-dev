#!/bin/bash
# Dictation with a real model on Linux (#511), the package's tests built already: the model is
# downloaded as the application does it, then French and English are dictated in a network namespace
# of its own, where nothing can be reached, and read by Piper, the system's Python running it. PulseAudio runs for real as another user, with an output
# nobody hears whose monitor is the microphone: heard, refused (a wrong cookie), and missing.
#
# Run as root, from Packages/VibeManagerKit. Usage: speech-model-linux.sh [small|large]
set -euo pipefail
export VIBE_SPEECH_VARIANT=${1:-small}
folder=$(mktemp -d)
sound=$(mktemp -d)
server=
cleanup() {
  [[ -z "$server" ]] || kill "$server" 2>/dev/null || true
  rm -rf "$folder" "$sound"
}
trap cleanup EXIT
export VIBE_SPEECH_MODELS="$folder" VIBE_SPEECH_PIPER="$folder/Piper"

run() {
  "$@" swift test --skip-build --force-resolved-versions --build-system native --filter 'WhisperTests|RealPiperTests'
}

echo "== The model, Piper and its voices, downloaded"
run env VIBE_SPEECH_PHASE=download

echo "== A microphone and speakers missing: no sound server"
run env PULSE_SERVER="unix:$sound/none" VIBE_SPEECH_MICROPHONE=missing VIBE_SPEECH_SPEAKERS=missing

id sound >/dev/null 2>&1 || useradd --system --create-home sound
head -c 256 /dev/urandom >"$sound/cookie"
head -c 256 /dev/urandom >"$sound/wrong"
chown -R sound "$sound"
chmod 755 "$sound"
chmod 644 "$sound/cookie" "$sound/wrong"
# `norewinds`: 50 ms ahead, as a sound card; otherwise the output is given two seconds of silence
# before the first sound, during which a voice cannot be stopped.
runuser -u sound -- env HOME="$sound" XDG_RUNTIME_DIR="$sound" pulseaudio -n --daemonize=no \
  --exit-idle-time=-1 --disallow-exit \
  -L "module-null-sink sink_name=quiet norewinds=1" \
  -L "module-native-protocol-unix socket=$sound/socket auth-cookie=$sound/cookie" \
  >"$sound/log" 2>&1 &
server=$!
export PULSE_SERVER="unix:$sound/socket"
for tries in $(seq 1 50); do
  PULSE_COOKIE="$sound/cookie" pactl set-default-source quiet.monitor 2>/dev/null && break
  if [[ "$tries" == 50 ]]; then
    cat "$sound/log"
    echo "PulseAudio did not start"
    exit 1
  fi
  sleep 0.2
done

echo "== A microphone refused by the sound server"
run env PULSE_COOKIE="$sound/wrong" VIBE_SPEECH_MICROPHONE=denied

echo "== French and English, offline"
run unshare --net env PULSE_COOKIE="$sound/cookie" VIBE_SPEECH_MICROPHONE=ready \
  VIBE_SPEECH_PHASE=offline VIBE_SPEECH_PULSE=server

# By themselves: the microphone above hears what the speakers play.
echo "== The speakers"
run env PULSE_COOKIE="$sound/cookie" VIBE_SPEECH_SPEAKERS=ready
