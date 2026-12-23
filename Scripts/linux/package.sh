#!/usr/bin/env bash
# Gathers what Polyvibe needs to run on a Linux machine without Swift (#513): the executable, the
# Swift runtime linked in, its resource folders, its text in every language, its icon and menu entry,
# the licences of what it carries, and install.sh, which installs them for the user; then the
# tar.gz a person downloads. `appimage.sh` makes the AppImage from the same folder.
#
# Usage: package.sh <swift build --show-bin-path> <output folder> [version] [build]
#        The folder made is <output folder>/Polyvibe-linux-x86_64, the archive beside it.
set -euo pipefail
bin_path=$1
output=$2
repository=$(cd "$(dirname "$0")/../.." && pwd)
# The Mac's version, unless the release gives its own.
version=${3:-$(sed -n 's/^MARKETING_VERSION *= *//p' "$repository/Configuration/Shared.xcconfig")}
build=${4:-1}
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ || ! "$build" =~ ^[0-9]+$ ]]; then
  echo "Not a version: $version ($build)" >&2
  exit 1
fi

name=Polyvibe-linux-x86_64
package="$output/$name"
mkdir -p "$package"
cp "$bin_path/Polyvibe" "$package/"
cp "$bin_path"/Vibe*.json "$package/"
# Resource bundles of the dependencies, if any, sit next to the executable.
find "$bin_path" -maxdepth 1 -name '*.resources' -exec cp -R {} "$package/" \;
# The text in every language, read next to the executable (#483). The compiler writes only inside the
# folder it runs in: the repository, then the files are copied.
(cd "$repository" && python3 Scripts/compile-xcstrings.py Packages/VibeManagerKit/Sources catalogs)
cp "$repository"/catalogs/*.json "$package/"
# The licences: Polyvibe's own, and those of everything it carries, whisper.cpp's included (#511).
cp "$repository/LICENSE" "$package/LICENSE.txt"
python3 "$repository/Scripts/third-party-notices.py" linux \
  "$repository/App/VibeManagerWindows/.build/checkouts" "$package/THIRD-PARTY-NOTICES.txt"
# Its version, which Foundation reads beside the executable as it does on the Mac
# (`ApplicationFacts`). No identifier: the user's defaults are named after one, and theirs would be
# lost.
cat >"$package/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleVersion</key>
  <string>$build</string>
</dict>
</plist>
PLIST

# Its menu entry, its icon and what installs them for the user (#493): the icon drawn from Design's at
# each size of the hicolor theme, the small drawing below 48 pixels.
cp "$repository/App/VibeManagerWindows/Linux/com.hadrienl.VibeManager.desktop" \
  "$repository/App/VibeManagerWindows/Linux/install.sh" \
  "$repository/App/VibeManagerWindows/Linux/LISEZMOI.txt" "$package/"
desktop-file-validate "$package/com.hadrienl.VibeManager.desktop"
for size in 16 24 32 48 64 128 256 512; do
  drawing="$repository/Design/AppIcon.svg"
  [[ "$size" -lt 48 ]] && drawing="$repository/Design/AppIcon-small.svg"
  mkdir -p "$package/icons/${size}x${size}"
  rsvg-convert -w "$size" -h "$size" "$drawing" \
    -o "$package/icons/${size}x${size}/com.hadrienl.VibeManager.png"
done
mkdir -p "$package/icons/scalable"
cp "$repository/Design/AppIcon.svg" "$package/icons/scalable/com.hadrienl.VibeManager.svg"

"$repository/Scripts/linux/check-libraries.sh" "$package/Polyvibe"
tar -czf "$output/$name.tar.gz" -C "$output" "$name"
