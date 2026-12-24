#!/usr/bin/env bash
# The end of a release, without a release (#516): what draft-release.sh accepts and refuses, on the
# Windows and Linux files the workflow has just made and stand-ins of the Mac's, which only its
# certificate can make. Nothing is sent anywhere.
#
# Usage: release-dry-run.sh <version> <build> <folder of the files>
set -euo pipefail
version=$1
build=$2
files=$(cd "$3" && pwd)
repository=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "== What a person downloads"
unzip -l "$files/Polyvibe-windows-x64.zip" >"$work/zip"
tar -tzf "$files/Polyvibe-linux-x86_64.tar.gz" >"$work/tar"
for text in README.txt LISEZMOI.txt LICENSE.txt THIRD-PARTY-NOTICES.txt; do
  grep -q " Polyvibe/$text\$" "$work/zip" || { echo "No $text in the portable archive"; exit 1; }
  grep -qx "Polyvibe-linux-x86_64/$text" "$work/tar" || { echo "No $text in the tar.gz"; exit 1; }
done
mkdir "$work/linux" "$work/windows"
tar -xzf "$files/Polyvibe-linux-x86_64.tar.gz" -C "$work/linux" Polyvibe-linux-x86_64/Info.plist
unzip -q "$files/Polyvibe-windows-x64.zip" Polyvibe/Info.plist -d "$work/windows"
for plist in "$work/linux/Polyvibe-linux-x86_64/Info.plist" "$work/windows/Polyvibe/Info.plist"; do
  # The version asked for, and no update to look for: this run has no key.
  grep -qF "<string>$version</string>" "$plist"
  grep -qF "<string>$build</string>" "$plist"
  if grep -q SUPublicEDKey "$plist"; then echo "A key in a dry run"; exit 1; fi
done

echo "== The Mac's stand-ins"
protocol=$(sed -n 's/^ *static let protocolVersion = \([0-9]*\)$/\1/p' \
  "$repository/Packages/VibeManagerKit/Sources/VibeTerminal/TerminalHostWire.swift")
echo "stand-in" >"$files/Polyvibe-$version.dmg"
echo "stand-in" >"$files/Polyvibe-$version.zip"
python3 "$repository/Scripts/checksums.py" "$files/Polyvibe-$version.dmg"
printf '{"version":"%s","build":"%s","archive":"Polyvibe-%s.zip","length":9,"edSignature":"stand-in","minimumSystemVersion":"14.0","hostProtocol":%s}\n' \
  "$version" "$build" "$version" "$protocol" >"$files/Polyvibe-$version.appcast.json"

draft() { "$repository/Scripts/draft-release.sh" "$version" "$build" "$files" --dry-run; }
refused() {
  if draft >"$work/log" 2>&1; then
    echo "FAILED: drafted with $1"
    exit 1
  fi
  echo "Refused, $1: $(grep 'draft-release:\|FAILED' "$work/log" | head -n 1)"
}

echo "== Without an update key"
draft

echo "== With one, of the moment"
"$repository/Scripts/sign-desktop-update.py" keys "$work/key"
DESKTOP_UPDATE_ED_PRIVATE_KEY=$(cat "$work/key/private-key.txt")
POLYVIBE_UPDATE_PUBLIC_KEY=$(cat "$work/key/public-key.txt")
export DESKTOP_UPDATE_ED_PRIVATE_KEY POLYVIBE_UPDATE_PUBLIC_KEY
ln -s "$files" "$work/files"
package() {
  local platform
  for platform in windows-x64 linux-x86_64; do
    mkdir -p "$work/Polyvibe-$platform"
    "$repository/Scripts/linux/properties.sh" "$work/Polyvibe-$platform" "$version" "$build"
  done
}
sign() {
  local platform=$1
  (cd "$work" && "$repository/Scripts/sign-release-update.py" "$platform")
}
unsigned() {
  if "$@" >"$work/log" 2>&1; then
    echo "FAILED: signed"
    exit 1
  fi
  echo "Refused: $(tail -n 1 "$work/log")"
}
# A package built before there was a key, then half a pair.
POLYVIBE_UPDATE_PUBLIC_KEY='' package
unsigned sign linux-x86_64
package
DESKTOP_UPDATE_ED_PRIVATE_KEY='' unsigned sign linux-x86_64
sign windows-x64
refused "one platform's update alone"
sign linux-x86_64
draft >"$work/log"
if grep -q 'does not look for updates' "$work/log"; then echo "FAILED: the notes say there is no update"; exit 1; fi

echo "== What must hold the draft back"
aside() { local name=$1; mv "$files/$name" "$work/aside"; }
back() { local name=$1; mv "$work/aside" "$files/$name"; }
for name in Polyvibe-windows-x64-setup.exe Polyvibe-linux-x86_64.tar.gz.sha256 "Polyvibe-$version.dmg"; do
  aside "$name"
  refused "no $name"
  back "$name"
done
touch "$files/Polyvibe-debug.zip"
refused "a file nobody expects"
rm "$files/Polyvibe-debug.zip"
cp "$files/Polyvibe-linux-x86_64.AppImage" "$work/aside"
echo changed >>"$files/Polyvibe-linux-x86_64.AppImage"
refused "a file changed after its checksum"
back Polyvibe-linux-x86_64.AppImage
for change in "s/\"build\":\"$build\"/\"build\":\"1\"/" 's/"length":9/"length":10/'; do
  cp "$files/Polyvibe-$version.appcast.json" "$work/aside"
  sed "$change" "$work/aside" >"$files/Polyvibe-$version.appcast.json"
  refused "an item of the Mac's feed that is wrong"
  back "Polyvibe-$version.appcast.json"
done
draft >/dev/null

echo "== The draft itself, before a stand-in of GitHub"
mkdir "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Answers what draft-release.sh asks, writes it down, and reaches nothing.
echo "$*" >>"$STUB_LOG"
case "$*" in
  *generate-notes*) echo "What changed" ;;
  "api --paginate"*/assets*) cat "$STUB_LOG.assets" ;;
  "api --paginate"*) echo -n "$STUB_EXISTING" ;;
  "release upload"*)
    [[ -z "$STUB_BROKEN" ]] || exit 1
    shift 3
    for file in "$@"; do
      [[ "$file" == --repo ]] && break
      echo "$file $(wc -c <"$file" | tr -d ' ')"
    done >"$STUB_LOG.assets"
    ;;
  *"--method POST"*) echo 42 ;;
esac
STUB
chmod +x "$work/bin/gh"
real() {
  : >"$work/calls"
  STUB_LOG="$work/calls" STUB_EXISTING=$1 STUB_BROKEN=$2 GITHUB_REPOSITORY=stand/in PATH="$work/bin:$PATH" \
    "$repository/Scripts/draft-release.sh" "$version" "$build" "$files" >"$work/log" 2>&1
}
real "" "" || { cat "$work/log"; exit 1; }
grep -q -- '-F draft=true -F prerelease=true' "$work/calls"
grep -q -- "--method PATCH repos/stand/in/releases/42 -f name=Polyvibe $version --jq" "$work/calls"
if grep -q DELETE "$work/calls"; then echo "FAILED: a complete draft deleted"; exit 1; fi
if real "" broken; then echo "FAILED: a broken upload passes"; exit 1; fi
grep -q -- '--method DELETE repos/stand/in/releases/42$' "$work/calls"
if grep -q PATCH "$work/calls"; then echo "FAILED: an incomplete draft made ready"; exit 1; fi
for state in published draft; do
  if real "$state https://example.org" ""; then echo "FAILED: drafted over a $state release"; exit 1; fi
  if grep -q 'POST\|DELETE\|PATCH\|upload' "$work/calls"; then echo "FAILED: a $state release touched"; exit 1; fi
  grep 'draft-release:' "$work/log"
done
echo "== Dry run passed: nothing was drafted"
