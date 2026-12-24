#!/usr/bin/env bash
# Waits for the Windows, Linux and Interface proof workflows of a commit to end, and fails unless all
# three are green (#516): Scripts/release.sh asks the same of CI, the Mac's. Needs GH_TOKEN and
# GITHUB_REPOSITORY.
#
# Usage: release-tests.sh <commit> [--no-wait]     --no-wait only says where they are
set -euo pipefail
commit=$1
wait=1
[[ "${2:-}" == "--no-wait" ]] && wait=0

# The conclusion of the latest run, `running`, or nothing when there is none.
state() {
  local workflow=$1
  gh run list --repo "$GITHUB_REPOSITORY" --commit "$commit" --workflow "$workflow" --json conclusion,status \
    --jq '.[0] | if . == null then "" elif .status == "completed" then .conclusion else "running" end'
}

failed=0
for workflow in windows.yml linux.yml interface-proof.yml; do
  waited=0
  while true; do
    # One failed request is not an answer: asked again, as if it still ran.
    found=$(state "$workflow") || found=unknown
    ((wait)) || break
    # Five minutes for a run to appear after a merge, three hours for it to end.
    case "$found" in
      running | unknown) ((waited < 10800)) || break ;;
      "") ((waited < 300)) || break ;;
      *) break ;;
    esac
    ((waited == 0)) && echo "Waiting for $workflow on $commit"
    sleep 60
    ((waited += 60))
  done
  echo "$workflow: ${found:-no run}"
  [[ "$found" == success ]] || failed=1
done
if ((wait && failed)); then
  echo "::error::Windows and Linux are not green on $commit: run the failed workflow again, then this job."
  exit 1
fi
