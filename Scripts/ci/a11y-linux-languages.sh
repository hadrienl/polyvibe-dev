#!/bin/bash
# a11y-linux.sh in each of the 16 translations (#500), four at a time, each with its own display and
# its own bus. A11Y_CATALOGS is the folder of the compiled catalogs.
#
# Usage: a11y-linux-languages.sh <Polyvibe executable> <output folder> [--report-only]
set -uo pipefail
scripts=$(dirname "$0")
executable=$1 output=$2
shift 2
: "${A11Y_CATALOGS:?}"
mapfile -t languages < <(
  find "$A11Y_CATALOGS" -maxdepth 1 -name 'VibePresentation.*.json' -printf '%f\n' |
    cut -d. -f2 | grep -vx en | sort
)
[[ ${#languages[@]} -eq 16 ]] || { echo "Languages found: ${languages[*]}"; exit 1; }
mkdir -p "$output"
failed=0
for ((start = 0; start < 16; start += 4)); do
  pids=()
  for ((index = start; index < start + 4; index++)); do
    language=${languages[index]}
    A11Y_LANGUAGE=$language A11Y_DISPLAY=$((100 + index)) \
      "$scripts/a11y-linux.sh" "$executable" "$output/$language" "$@" \
      >"$output/$language.log" 2>&1 &
    pids+=($!)
  done
  for ((offset = 0; offset < 4; offset++)); do
    wait "${pids[offset]}" && continue
    failed=1
    echo "${languages[start + offset]} failed"
  done
done
for language in "${languages[@]}"; do
  echo "== $language"
  grep -E 'PROBLEM|problem\(s\)|FAILED|Error' "$output/$language.log" | sort | uniq -c
done
exit "$failed"
