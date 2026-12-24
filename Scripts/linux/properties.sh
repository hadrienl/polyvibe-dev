#!/usr/bin/env bash
# Gives a Linux package its version, in the Info.plist that Foundation reads beside the executable as
# it does on the Mac (`ApplicationFacts`). No identifier: the user's defaults are named after one, and
# theirs would be lost. With it, what its updates need (#515, `UpdatePackage`), from the environment:
#   POLYVIBE_UPDATE_PUBLIC_KEY  the public half of the key that signs them, in base 64
#                               (Scripts/sign-desktop-update.py). Without it the application looks
#                               for none, and says so in its settings.
#   POLYVIBE_UPDATE_FEED        another feed than polyvibe.dev's, for a test.
#   POLYVIBE_DISPLAY_NAME       the window's title, for a local build (local-build.sh).
#
# Usage: properties.sh <package folder> <version> <build>
set -euo pipefail
package=$1
version=$2
build=$3
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ || ! "$build" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "Not a version: $version ($build)" >&2
  exit 1
fi
updates=
if [[ -n "${POLYVIBE_UPDATE_PUBLIC_KEY:-}" ]]; then
  if [[ ! "$POLYVIBE_UPDATE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo "POLYVIBE_UPDATE_PUBLIC_KEY is not a key" >&2
    exit 1
  fi
  updates="
  <key>SUPublicEDKey</key>
  <string>$POLYVIBE_UPDATE_PUBLIC_KEY</string>
  <key>SUFeedURL</key>
  <string>${POLYVIBE_UPDATE_FEED:-https://polyvibe.dev/appcast-linux.json}</string>"
fi
name=
if [[ -n "${POLYVIBE_DISPLAY_NAME:-}" ]]; then
  escaped=$(printf '%s' "$POLYVIBE_DISPLAY_NAME" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  name="
  <key>CFBundleDisplayName</key>
  <string>$escaped</string>"
fi
cat >"$package/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleVersion</key>
  <string>$build</string>$name$updates
</dict>
</plist>
PLIST
