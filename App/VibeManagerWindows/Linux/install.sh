#!/usr/bin/env bash
# Installs Polyvibe for the current user, from the folder this script is in (#493): the program and
# its text in every language under ~/.local/lib/polyvibe, its menu entry
# (com.hadrienl.VibeManager.desktop, named after the application's identifier, as GNOME and KDE
# match a window to its entry) and its icon in the hicolor theme. Run it again, or a newer one's, to
# update; `install.sh --uninstall` removes all three, and is installed with them. The user's data is
# elsewhere (~/.local/share/com.hadrienl.VibeManager) and never touched.
#
# `install.sh --appimage <image>`, which the AppImage runs as it opens (#513), installs the menu entry
# and the icon alone, the entry starting the image; with `--uninstall` it removes them. A program
# installed as above keeps its entry: the image leaves it alone.
set -euo pipefail

source=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
program="$HOME/.local/lib/polyvibe"
id=com.hadrienl.VibeManager
entry="$data/applications/$id.desktop"
icons="$data/icons/hicolor"

refresh() {
  command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" || true
  # Without gtk-update-icon-cache — often so on KDE — a cache another application left would hide
  # the icons: GTK trusts it while the theme's folder is not newer than it.
  [[ -d "$icons" ]] && touch "$icons"
  command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$icons" || true
}

remove_entry() {
  rm -f "$entry"
  find "$icons" -name "$id.*" -delete 2>/dev/null || true
  refresh
}

install_icons() {
  for size in "$source"/icons/*; do
    name=$(basename "$size")
    mkdir -p "$icons/$name/apps"
    cp "$size"/* "$icons/$name/apps/"
  done
}

# The entry's `Exec` for a program, whatever the PATH: its path quoted as the Desktop Entry
# specification wants — `\`, `"`, `` ` `` and `$` escaped inside the quotes, `%` doubled —, then `\`
# escaped again, as in any of the entry's strings.
exec_line() {
  local quoted=$1
  quoted=${quoted//\\/\\\\}
  quoted=${quoted//\"/\\\"}
  quoted=${quoted//\`/\\\`}
  quoted=${quoted//\$/\\\$}
  quoted=${quoted//%/%%}
  quoted=${quoted//\\/\\\\}
  printf 'Exec="%s"\n' "$quoted"
}

# The package's entry, starting the program given.
entry_for() {
  local target=$1 line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "Exec=Polyvibe" ]]; then exec_line "$target"; else printf '%s\n' "$line"; fi
  done <"$source/$id.desktop"
}

if [[ "${1:-}" == "--appimage" ]]; then
  image=$2
  if [[ -x "$program/Polyvibe" && -f "$entry" ]] && grep -qxF "$(exec_line "$program/Polyvibe")" "$entry"; then
    exit 0
  fi
  if [[ "${3:-}" == "--uninstall" ]]; then
    remove_entry
    echo "Polyvibe removed from the applications: delete $image to remove it."
    exit 0
  fi
  # `TryExec` hides the entry once the image is deleted. The version has the icons installed again
  # with each new one.
  wanted=$(
    entry_for "$image"
    printf 'TryExec=%s\n' "${image//\\/\\\\}"
    sed -n '/CFBundleShortVersionString/{n;s|.*<string>\(.*\)</string>.*|X-Polyvibe-Version=\1|p;}' \
      "$source/../../bin/Info.plist"
  )
  if [[ -f "$entry" && "$(cat "$entry")" == "$wanted" ]]; then exit 0; fi
  mkdir -p "$(dirname "$entry")"
  install_icons
  printf '%s\n' "$wanted" >"$entry"
  refresh
  exit 0
fi

if [[ "${1:-}" == "--uninstall" ]]; then
  rm -rf "$program"
  remove_entry
  echo "Polyvibe removed."
  exit 0
fi

mkdir -p "$program" "$(dirname "$entry")"
# Run from where it is installed, it only puts the entry back.
if [[ ! "$source" -ef "$program" ]]; then
  # Copied beside, then put in place: the program running — the application, or the terminal host
  # that outlives it with the agents kept — keeps the file it started from, which cannot be written
  # over while it runs (`Text file busy`).
  cp "$source/Polyvibe" "$program/Polyvibe.new"
  chmod 755 "$program/Polyvibe.new"
  mv -f "$program/Polyvibe.new" "$program/Polyvibe"
  cp "$source"/*.json "$program/" 2>/dev/null || true
  find "$source" -maxdepth 1 -name '*.resources' -exec cp -R {} "$program/" \;
  cp "$source/Info.plist" "$source/LICENSE.txt" "$source/THIRD-PARTY-NOTICES.txt" "$program/"
  # What `--uninstall` needs, once the folder downloaded is gone.
  cp "$source/install.sh" "$program/install.sh.new"
  chmod 755 "$program/install.sh.new"
  mv -f "$program/install.sh.new" "$program/install.sh"
fi
install_icons
entry_for "$program/Polyvibe" >"$entry"
refresh
echo "Polyvibe installed: it is in the applications, under Development."
