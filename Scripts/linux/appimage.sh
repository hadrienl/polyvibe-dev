#!/usr/bin/env bash
# Makes Polyvibe's AppImage (#513) from the folder package.sh gathered. It carries that folder and
# nothing of the system's: GTK 4, WebKitGTK and libsecret stay the distribution's. The executable is
# at usr/bin/Polyvibe, where ExecutablePeerVerifier knows it from one image to the next.
#
# Usage: appimage.sh <package folder> <output AppImage>
set -euo pipefail
package=$(cd "$1" && pwd)
output=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Both free (MIT), pinned; the runtime is what mounts the image, put at its head.
fetch() {
  local name=$1 address=$2 hash=$3
  curl -fsSL --retry 3 -o "$work/$name" "$address"
  echo "$hash  $work/$name" | sha256sum --check --quiet
}
fetch appimagetool \
  https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
  ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0
fetch runtime \
  https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 \
  2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
chmod +x "$work/appimagetool"

image="$work/Polyvibe.AppDir"
id=com.hadrienl.VibeManager
mkdir -p "$image/usr/bin" "$image/usr/share/polyvibe"
cp -R "$package"/. "$image/usr/bin/"
# What the desktop integration needs, out of the program's own folder.
mv "$image/usr/bin/install.sh" "$image/usr/bin/icons" "$image/usr/bin/$id.desktop" \
  "$image/usr/bin/LICENSE.txt" "$image/usr/bin/THIRD-PARTY-NOTICES.txt" "$image/usr/share/polyvibe/"
# The archive's, not the image's.
rm -f "$image/usr/bin/LISEZMOI.txt" "$image/usr/bin/README.txt"
chmod 755 "$image/usr/bin/Polyvibe" "$image/usr/share/polyvibe/install.sh"
install -m 755 "$here/AppRun" "$image/AppRun"
cp "$image/usr/share/polyvibe/$id.desktop" "$image/"
cp "$image/usr/share/polyvibe/icons/256x256/$id.png" "$image/$id.png"
cp "$image/$id.png" "$image/.DirIcon"

# Extracted rather than mounted: a container has no FUSE.
ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 "$work/appimagetool" --no-appstream \
  --runtime-file "$work/runtime" "$image" "$output"
chmod 755 "$output"
