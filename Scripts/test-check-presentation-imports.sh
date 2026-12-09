#!/bin/zsh

# `Scripts/check-presentation-imports.sh` against sources written for the occasion: it refuses every
# form of import of an interface framework, and accepts the modules a model may import. Run by
# `Scripts/ci.sh`.

set -euo pipefail

readonly check="${0:A:h}/check-presentation-imports.sh"
readonly fixtures="$(mktemp -d)"
trap 'rm -rf "$fixtures"' EXIT

# A Swift file holding `body`.
source_file() {
  local name="$1" body="$2"
  print -r -- "$body" > "$fixtures/$name.swift"
  print -r -- "$fixtures/$name.swift"
}

expect() {
  local outcome="$1" description="$2" file="$3"
  if "$check" "$file" > /dev/null 2>&1; then
    [[ "$outcome" == accepted ]] || { echo "FAIL: $description was accepted" >&2; exit 1; }
  else
    [[ "$outcome" == refused ]] || { echo "FAIL: $description was refused" >&2; exit 1; }
  fi
  echo "ok: $description $outcome"
}

expect accepted "a model's own imports" "$(source_file model '
import Foundation
import Observation
import VibeApplication
import VibeDomain')"
expect accepted "a module whose name only begins like one" "$(source_file prefix 'import AppKitless')"
expect accepted "a comment naming AppKit" "$(source_file comment '// NSWorkspace, on the Mac: see import AppKit in VibeUI.')"
expect refused "AppKit" "$(source_file appkit 'import AppKit')"
expect refused "SwiftUI" "$(source_file swiftui '
import Foundation
import SwiftUI')"
expect refused "Cocoa, which brings AppKit" "$(source_file cocoa 'import Cocoa')"
expect refused "an indented import behind canImport" "$(source_file conditional '
#if canImport(AppKit)
  import AppKit
#endif')"
expect refused "an attributed import" "$(source_file attributed '@preconcurrency import AppKit')"
expect refused "a re-export" "$(source_file exported '@_exported import SwiftUI')"
expect refused "one declaration" "$(source_file declaration 'import struct SwiftUI.Color')"
expect refused "a submodule" "$(source_file submodule 'import AppKit.NSColor')"
expect refused "WebKit" "$(source_file webkit 'import WebKit')"
expect refused "the one bad file among good ones" "$(source_file mixed 'import VibeDomain
import UIKit')"
expect refused "an import ended by a semicolon" "$(source_file semicolon '#if canImport(AppKit)
  import AppKit;
#endif')"
expect refused "a second import on one line" "$(source_file sameline 'import Foundation; import AppKit')"
expect refused "SwiftUICore" "$(source_file swiftuicore 'import SwiftUICore')"
expect refused "a file that cannot be read" "$fixtures/missing.swift"

echo "check-presentation-imports.sh behaves as expected."
