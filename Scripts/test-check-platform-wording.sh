#!/bin/zsh

# `Scripts/check-platform-wording.sh` against catalogs written for the occasion. Run by
# `Scripts/ci.sh`.

set -euo pipefail

readonly check="${0:A:h}/check-platform-wording.sh"
readonly fixtures="$(mktemp -d)"
trap 'rm -rf "$fixtures"' EXIT

# `expect <accepted|refused> <description> <strings, a JSON object>`
expect() {
  local outcome="$1" description="$2" file="$fixtures/catalog.xcstrings" found=refused
  print -r -- "{\"strings\": $3}" > "$file"
  if "$check" "$file" > /dev/null 2>&1; then found=accepted; fi
  [[ "$found" == "$outcome" ]] || { echo "FAIL: $description was $found" >&2; exit 1; }
  echo "ok: $description $outcome"
}

fr() { print -r -- "{\"localizations\": {\"fr\": {\"stringUnit\": {\"value\": \"$1\"}}}}"; }

expect accepted "a sentence without a Mac" "{\"Close\": $(fr Fermer)}"
expect refused "a Mac without its twin" "{\"Kept on this Mac.\": $(fr 'Sur ce Mac.')}"
expect accepted "a Mac and its twin" "{\"Kept on this Mac.\": $(fr 'Sur ce Mac.'),
  \"Kept on this computer.\": $(fr 'Sur cet ordinateur.')}"
expect refused "a twin whose translation names the Mac" "{\"Kept on this Mac.\": $(fr 'Sur ce Mac.'),
  \"Kept on this computer.\": $(fr 'Sur ce Mac.')}"
expect refused "several Macs" "{\"Works on your Macs.\": $(fr 'Sur vos Macs.')}"
expect refused "a translation alone that names the Mac" "{\"Kept here.\": $(fr 'Gardé sur ce Mac.')}"
expect refused "a sentence about System Settings" "{\"Open System Settings\": $(fr 'Ouvrir')}"
expect accepted "a sound of macOS" "{\"A sound of macOS\": $(fr 'Un son de macOS')}"
