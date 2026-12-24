#!/usr/bin/env bash
# A Release build to try out before a pull request is merged, named after what it carries, as
# Scripts/local-build.sh does on the Mac (#516): "Polyvibe #159" in the window's title.
#
#   Scripts/linux/local-build.sh            # labelled after the branch's ticket (#159), or the commit
#   Scripts/linux/local-build.sh "#159 b"   # labelled as given
#
# The package lands in ~/Downloads/Polyvibe-local-<commit>/. It looks for no update. Launch it as an
# isolated copy, as the last line says: otherwise it opens the sessions of the Polyvibe in use.
set -euo pipefail
repository=$(cd "$(dirname "$0")/../.." && pwd)
commit=$(git -C "$repository" rev-parse --short HEAD)
branch=$(git -C "$repository" branch --show-current)

# The ticket in the branch's name — feat/159-window-title, fix/106-… — or else the commit.
label=${1:-}
if [[ -z "$label" ]]; then
  if [[ "$branch" =~ /([0-9]+)(-|$) ]]; then label="#${BASH_REMATCH[1]}"; else label=$commit; fi
fi

output="$HOME/Downloads/Polyvibe-local-$commit"
rm -rf "$output"
unset POLYVIBE_UPDATE_PUBLIC_KEY
POLYVIBE_DISPLAY_NAME="Polyvibe $label" "$repository/Scripts/linux/build.sh" "$output" 1.0.0-local
echo "==> Polyvibe $label:"
echo "VIBE_DATA_DIRECTORY=\"$output-data\" \"$output/Polyvibe-linux-x86_64/Polyvibe\""
