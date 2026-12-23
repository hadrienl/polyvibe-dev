#!/bin/zsh

# A sentence that Windows and Linux may show and that says "this Mac" has a twin that says "this
# computer", in every language (#500): `HostPlatform.isMac` picks one. Read from the catalogs of the
# modules built on every system; those of the Mac's own interface are left out. Run by
# `Scripts/ci.sh`; given catalogs as arguments, it checks those instead of the repository's.

set -euo pipefail

readonly repository_root="${0:A:h:h}"

if (( $# > 0 )); then
  catalogs=("$@")
else
  cd "$repository_root"
  catalogs=(Packages/VibeManagerKit/Sources/**/*.xcstrings(N))
  # Built on the Mac only.
  catalogs=(${catalogs:#*/(VibeUI|VibeConversationUI|VibeTerminalUI|VibeComposition)/*})
fi

if (( ${#catalogs} == 0 )); then
  echo "No string catalog found." >&2
  exit 1
fi

# Said on the Mac alone: its alert sounds, and the folders macOS protects.
readonly mac_only='["A sound of macOS", "The alert sound of macOS",
  "macOS protects %@: it may ask for permission the first time the agent reads this folder."]'

readonly problems='
  def twin: gsub("\\bthis Mac\\b"; "this computer") | gsub("\\bthe Mac\\b"; "the computer");
  def names_mac: test("\\bMac(OS)?\\b|macOS|Finder|System Settings|⌘|⌥");
  .strings as $strings
  | $strings | keys_unsorted[] | . as $key
  | if IN($mac_only[]) then empty
    elif names_mac then
      (twin) as $twin
      | if ($twin | names_mac) then "\($key)\tnames the Mac and has no wording for a computer"
        elif $strings[$twin] == null then "\($key)\tits twin is missing: \($twin)"
        else ($strings[$twin].localizations // {} | to_entries[]
          | select([.value | .. | objects | .stringUnit?.value? // empty | names_mac] | any)
          | "\($twin)\tthe \(.key) translation names the Mac") end
    else empty end
'

failed=0
for catalog in $catalogs; do
  if ! report=$(/usr/bin/jq -r --argjson mac_only "$mac_only" "$problems" "$catalog"); then
    echo "$catalog: not a readable string catalog" >&2
    failed=1
    continue
  fi
  if [[ -n "$report" ]]; then
    while IFS=$'\t' read -r key reason; do
      echo "$catalog: \"$key\": $reason" >&2
    done <<< "$report"
    failed=1
  fi
done

if (( failed )); then
  echo "Windows and Linux would speak of a Mac." >&2
  exit 1
fi
echo "Nothing names the Mac on Windows and Linux, in ${#catalogs} catalog(s)."
