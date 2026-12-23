#!/usr/bin/env bash
# Says which libraries an executable lacks on this machine, and which it needs that Polyvibe does not
# declare (system-libraries.txt) (#513). Fails in either case.
#
# Usage: check-libraries.sh <executable>
set -euo pipefail
executable=$1
declared=$(dirname "$0")/system-libraries.txt
status=0

resolved=$(ldd "$executable" 2>&1) || { echo "$resolved"; exit 1; }
# A library missing, or there without a version of a symbol that is needed.
if grep -E 'not found' <<<"$resolved"; then
  echo "FAILED: a library is missing" >&2
  status=1
fi
# What the executable itself names, read from the file: `ldd` also lists what its libraries need.
if command -v readelf >/dev/null; then
  needed=$(readelf -d "$executable" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p')
  [[ -n "$needed" ]]
  while IFS= read -r library; do
    if ! grep -qxF "$library" "$declared"; then
      echo "FAILED: $library is needed and not declared in $(basename "$declared")" >&2
      status=1
    fi
  done <<<"$needed"
fi
[[ "$status" -eq 0 ]] && echo "OK: every library is there, and declared"
exit "$status"
