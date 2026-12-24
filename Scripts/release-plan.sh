#!/usr/bin/env bash
# What the Windows and Linux jobs of a release need to know before they build (#516): the version, and
# the build number Scripts/release.sh gives the Mac's (the number of commits, `.1` for a final version).
# In the release workflow, refuses a tag that is not on the commit built, or not on main, as
# release.sh does.
#
# Usage: release-plan.sh <version> [--dry-run]     prints `version=…` and `build=…`
set -euo pipefail
version=$1
fail() {
  echo "release-plan: $*" >&2
  exit 1
}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || fail "not a version: $version"
[[ "$(git rev-parse --is-shallow-repository)" == false ]] || fail "the commits cannot be counted in a shallow clone"
if [[ "${2:-}" != "--dry-run" ]]; then
  [[ "$(git rev-parse -q --verify "refs/tags/v$version^{commit}" || true)" == "$(git rev-parse HEAD)" ]] \
    || fail "the tag v$version does not name the commit being built"
  git merge-base --is-ancestor HEAD origin/main || fail "the tagged commit is not on main"
fi
build=$(git rev-list --count HEAD)
[[ "$version" == *-* ]] || build="$build.1"
echo "version=$version"
echo "build=$build"
