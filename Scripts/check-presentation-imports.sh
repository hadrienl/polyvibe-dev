#!/bin/zsh

# VibePresentation holds the models of the interface, shared by the Mac and by Windows and Linux
# (#492): none of its files imports a framework of Apple's interface. What a model needed of one —
# the clipboard, the file manager, the alert sound — goes through a port, answered by each
# platform's views. Any form of import is refused: plain, `@preconcurrency`, `@_exported`, of one
# declaration (`import struct SwiftUI.Color`), of a submodule (`import AppKit.NSColor`), or behind
# `#if canImport(…)`, which the Mac would still compile. Given files, checks them; otherwise every
# source of VibePresentation. Run by `Scripts/ci.sh`.

set -euo pipefail
setopt extended_glob

readonly repository_root="${0:A:h:h}"
readonly forbidden='AppKit|SwiftUI|SwiftUICore|Cocoa|UIKit|WebKit'

if (( $# > 0 )); then
  sources=("$@")
else
  cd "$repository_root"
  sources=(Packages/VibeManagerKit/Sources/VibePresentation/**/*.swift(N))
fi

if (( ${#sources} == 0 )); then
  echo "No source of VibePresentation found." >&2
  exit 1
fi

# An import, whatever its attributes and its kind, of one of the forbidden modules or of a part of it,
# at the start of a line or after a `;`.
readonly import_line="(^|;)[[:space:]]*(@[[:alnum:]_]+(\([^)]*\))?[[:space:]]+)*import[[:space:]]+((typealias|struct|class|enum|protocol|let|var|func)[[:space:]]+)?($forbidden)([.;[:space:]]|$)"

failed=0
for file in $sources; do
  grep_status=0
  found=$(/usr/bin/grep -nE "$import_line" "$file") || grep_status=$?
  if (( grep_status > 1 )); then
    echo "$file: could not be read." >&2
    failed=1
  elif (( grep_status == 0 )); then
    while IFS= read -r line; do
      echo "$file:${line%%:*}: imports an interface framework: ${line#*:}" >&2
    done <<< "$found"
    failed=1
  fi
done

if (( failed )); then
  echo "VibePresentation is shared with Windows and Linux: inject a port instead (docs/architecture/0047-windows-linux-port.md)." >&2
  exit 1
fi
echo "No file of VibePresentation imports an interface framework (${#sources} files)."
