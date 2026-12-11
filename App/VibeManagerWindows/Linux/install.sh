#!/usr/bin/env bash
# Installs Polyvibe for the current user, from the folder this script is in (#493): the program and
# its text in every language under ~/.local/lib/polyvibe, its menu entry
# (com.hadrienl.VibeManager.desktop, named after the application's identifier, as GNOME and KDE
# match a window to its entry) and its icon in the hicolor theme. Run it again to update;
# `install.sh --uninstall` removes all three.
set -euo pipefail

source=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
program="$HOME/.local/lib/polyvibe"
entry="$data/applications/com.hadrienl.VibeManager.desktop"
icons="$data/icons/hicolor"

refresh() {
  command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" || true
  command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$icons" || true
}

if [[ "${1:-}" == "--uninstall" ]]; then
  rm -rf "$program"
  rm -f "$entry"
  find "$icons" -name 'com.hadrienl.VibeManager.*' -delete 2>/dev/null || true
  refresh
  echo "Polyvibe removed."
  exit 0
fi

mkdir -p "$program" "$(dirname "$entry")"
cp "$source/Polyvibe" "$program/"
cp "$source"/*.json "$program/" 2>/dev/null || true
find "$source" -maxdepth 1 -name '*.resources' -exec cp -R {} "$program/" \;
for size in "$source"/icons/*; do
  name=$(basename "$size")
  mkdir -p "$icons/$name/apps"
  cp "$size"/* "$icons/$name/apps/"
done
# The entry starts the program where it was installed, whatever the PATH.
sed "s|^Exec=Polyvibe$|Exec=\"$program/Polyvibe\"|" "$source/com.hadrienl.VibeManager.desktop" >"$entry"
refresh
echo "Polyvibe installed: it is in the applications, under Development."
