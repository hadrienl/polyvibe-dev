#!/bin/bash
# The packaged Polyvibe on several distributions at once, each in its container (distribution-linux.sh).
# Their output is shown as it comes, each line under its distribution's name, and kept in the output
# folder. Each has a limit of its own, for its image then for its run: past it, what still runs in the
# container is shown and the distribution fails. A distribution that stays stuck is never tried again.
#
# Usage: distributions-linux.sh <repository> <package folder> <output folder> <image>...
#   DISTRIBUTION_PULL_LIMIT, DISTRIBUTION_RUN_LIMIT: the limits, in seconds.
set -euo pipefail
repository=$1
package=$2
output=$3
shift 3
: "${1:?no image given}"
pull_limit=${DISTRIBUTION_PULL_LIMIT:-240}
run_limit=${DISTRIBUTION_RUN_LIMIT:-480}
mkdir -p "$output"

# Runs a command under a limit; says so and answers 124 when the limit stopped it, whatever the
# command answered. KILL: the first process of a container ignores the others.
limited() {
  local limit=$1 start=$SECONDS code=0
  shift
  timeout -s KILL "$limit" "$@" || code=$?
  if ((code != 0 && SECONDS - start >= limit)); then code=124; fi
  return "$code"
}

distribution() {
  local image=$1 container=$2 code=0
  echo "-- downloading the image"
  limited "$pull_limit" docker pull --quiet "$image" || code=$?
  if ((code == 124)); then echo "BLOCKED: the image is still not there after $pull_limit s"; fi
  if ((code != 0)); then return "$code"; fi

  echo "-- starting the container"
  limited "$run_limit" docker run --name "$container" -v "$repository:/repository:ro" \
    -v "$package:/package:ro" "$image" \
    bash /repository/Scripts/ci/distribution-linux.sh /repository /package || code=$?
  if ((code == 124)); then
    echo "BLOCKED: still running after $run_limit s, with these processes:"
    timeout -s KILL 20 docker top "$container" -eo pid,etime,stat,args || true
  fi
  timeout -s KILL 30 docker rm -f "$container" >/dev/null || true
  return "$code"
}

names=()
pids=()
for image in "$@"; do
  name=${image%%@*}
  file="$output/${name//:/-}.log"
  { distribution "$image" "polyvibe-${name//:/-}-$$" 2>&1 | tee "$file" | sed -u "s/^/[$name] /"; } &
  names+=("$name")
  pids+=($!)
done

status=0
results=()
for index in "${!pids[@]}"; do
  code=0
  wait "${pids[$index]}" || code=$?
  step=$(grep '^-- ' "$output/${names[$index]//:/-}.log" | tail -n 1 || true)
  case $code in
    0) results+=("OK: ${names[$index]}") ;;
    124) results+=("BLOCKED: ${names[$index]}, at: ${step#-- }") ;;
    *) results+=("FAILED: ${names[$index]}, code $code, at: ${step#-- }") ;;
  esac
  if ((code != 0)); then status=1; fi
done
echo "== Distributions"
printf '%s\n' "${results[@]}"
exit "$status"
