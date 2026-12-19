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
  # Without gtk-update-icon-cache — often so on KDE — a cache another application left would hide
  # the icons: GTK trusts it while the theme's folder is not newer than it.
  [[ -d "$icons" ]] && touch "$icons"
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
# Copied beside, then put in place: the program running — the application, or the terminal host
# that outlives it with the agents kept — keeps the file it started from, which cannot be written
# over while it runs (`Text file busy`).
cp "$source/Polyvibe" "$program/Polyvibe.new"
chmod 755 "$program/Polyvibe.new"
mv -f "$program/Polyvibe.new" "$program/Polyvibe"
cp "$source"/*.json "$program/" 2>/dev/null || true
find "$source" -maxdepth 1 -name '*.resources' -exec cp -R {} "$program/" \;
for size in "$source"/icons/*; do
  name=$(basename "$size")
  mkdir -p "$icons/$name/apps"
  cp "$size"/* "$icons/$name/apps/"
done
# The entry starts the program where it was installed, whatever the PATH: its path quoted as the
# Desktop Entry specification wants — `\`, `"`, `` ` `` and `$` escaped inside the quotes, `%`
# doubled —, then `\` escaped again, as in any of the entry's strings.
quoted=$program/Polyvibe
quoted=${quoted//\\/\\\\}
quoted=${quoted//\"/\\\"}
quoted=${quoted//\`/\\\`}
quoted=${quoted//\$/\\\$}
quoted=${quoted//%/%%}
quoted=${quoted//\\/\\\\}
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" == "Exec=Polyvibe" ]]; then line="Exec=\"$quoted\""; fi
  printf '%s\n' "$line"
done <"$source/com.hadrienl.VibeManager.desktop" >"$entry"
refresh
echo "Polyvibe installed: it is in the applications, under Development."
