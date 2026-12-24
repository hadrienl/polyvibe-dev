#!/usr/bin/env bash
# Builds Polyvibe for Linux in release and gathers its package and its tar.gz (package.sh): what the
# release workflow and local-build.sh both run (#516). The packages it needs on Ubuntu 24.04 are those
# of the job `linux-build` of .github/workflows/release.yml, with Swift 6.4.2.
#
# Usage: build.sh <output folder> [version] [build]
#        package.sh and properties.sh say what the environment may give.
set -euo pipefail
mkdir -p "$1"
output=$(cd "$1" && pwd)
shift
cd "$(dirname "$0")/../.."

# The Swift runtime and Foundation linked in: the machine needs GTK 4 alone, and no Swift.
options=(--package-path App/VibeManagerWindows -c release --force-resolved-versions
  --build-system native --static-swift-stdlib)
swift package --package-path App/VibeManagerWindows resolve --force-resolved-versions
swift build "${options[@]}" --product Polyvibe
bin_path=$(swift build "${options[@]}" --show-bin-path)
python3 Scripts/compile-xcstrings.py Packages/VibeManagerKit/Sources "$bin_path"
Scripts/linux/package.sh "$bin_path" "$output" "$@"
# WebKitGTK may be missing from a machine: the application must start without it (#506).
if ldd "$output/Polyvibe-linux-x86_64/Polyvibe" | grep -i webkit; then
  echo "Polyvibe is linked to WebKitGTK" >&2
  exit 1
fi
