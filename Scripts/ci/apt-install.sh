#!/bin/bash
# Installs Ubuntu packages in the Linux CI's container (#490). An Ubuntu mirror can list a package
# in its index while the file is not there yet, or no longer: apt then stops on « 404 Not Found ».
# The index is then fetched again and the install tried again, three times at most, a little later
# each time. Any other failure stops at once.
set -uo pipefail
log=$(mktemp)
for attempt in 1 2 3; do
  apt-get update || exit 1
  if apt-get install -y --no-install-recommends "$@" 2>&1 | tee "$log"; then
    exit 0
  fi
  if ! grep -q '^E: Failed to fetch' "$log"; then
    exit 1
  fi
  echo "apt-install: a package is missing on the mirror (attempt $attempt); fetching the index again."
  sleep $((attempt * 30))
done
echo "apt-install: packages still missing on the mirror after three attempts." >&2
exit 1
