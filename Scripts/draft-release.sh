#!/usr/bin/env bash
# Drafts a release on GitHub with the files of the three platforms (#516, ADR 0021): the last job of
# .github/workflows/release.yml, which only runs once every platform has given its own. Nothing is
# created before every check has passed, and publishing the draft stays the maintainer's.
#
# It checks that the files are those expected and no other, that each one matches its SHA-256, and that
# what the update feeds will read of them says this version, this build and the right sizes.
#
# Usage: draft-release.sh <version> <build> <folder> [--dry-run]
#        --dry-run stops before GitHub is asked anything. Otherwise GH_TOKEN and GITHUB_REPOSITORY.
set -euo pipefail
version=$1
build=$2
folder=$3
dry_run=0
[[ "${4:-}" == "--dry-run" ]] && dry_run=1
fail() {
  echo "draft-release: $*" >&2
  exit 1
}
cd "$folder"

mac=("Polyvibe-$version.dmg" "Polyvibe-$version.zip" "Polyvibe-$version.appcast.json")
desktop=(Polyvibe-windows-x64-setup.exe Polyvibe-windows-x64.zip
  Polyvibe-linux-x86_64.AppImage Polyvibe-linux-x86_64.tar.gz)
# Signed when there is a key, for both platforms or for none (sign-release-update.py).
updates=("Polyvibe-$version-windows-x64.update.json" "Polyvibe-$version-linux-x86_64.update.json")

files=("${mac[@]}" "${desktop[@]}")
sums=("Polyvibe-$version.dmg.sha256")
for file in "${desktop[@]}"; do sums+=("$file.sha256"); done
files+=("${sums[@]}")
signed=0
if [[ -e "${updates[0]}" || -e "${updates[1]}" ]]; then
  signed=1
  files+=("${updates[@]}")
fi
for file in "${files[@]}"; do
  [[ -s "$file" ]] || fail "$file is missing or empty"
done
unexpected=$(comm -13 <(printf '%s\n' "${files[@]}" | LC_ALL=C sort) <(find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort))
[[ -z "$unexpected" ]] || fail "unexpected: $unexpected"

for sum in "${sums[@]}"; do
  # The sum of its own file, and of that one alone.
  [[ "$(awk '{ print $2 }' "$sum")" == "${sum%.sha256}" ]] || fail "$sum is not the sum of ${sum%.sha256}"
  sha256sum --check "$sum"
done

# What publish-appcast.sh will read: one wrong item of the Mac's would stop every feed, the Mac's too.
python3 - "$version" "$build" "Polyvibe-$version.appcast.json" $( ((signed)) && printf '%s ' "${updates[@]}") <<'PYTHON'
import hashlib, json, pathlib, sys

version, build, mac, *desktop = sys.argv[1:]
archives = {mac: f"Polyvibe-{version}.zip"}
for name in desktop:
    windows = name.endswith("-windows-x64.update.json")
    archives[name] = "Polyvibe-windows-x64-setup.exe" if windows else "Polyvibe-linux-x86_64.AppImage"
protocols = set()
for name, archive in archives.items():
    item = json.loads(pathlib.Path(name).read_text("utf-8"))
    data = pathlib.Path(archive).read_bytes()
    expected = {"version": version, "build": build, "archive": archive, "length": len(data)}
    if name != mac:
        expected["sha256"] = hashlib.sha256(data).hexdigest()
    for key, value in expected.items():
        if item.get(key) != value:
            sys.exit(f"draft-release: {name}: {key} is {item.get(key)!r}, not {value!r}")
    if not item.get("edSignature"):
        sys.exit(f"draft-release: {name} is not signed")
    protocols.add(item["hostProtocol"])
if len(protocols) != 1:
    sys.exit(f"draft-release: the platforms do not speak the same host protocol: {protocols}")
PYTHON

# Below the marker, which the update windows and the feeds stop at (ADR 0033).
notes() {
  cat <<NOTES
<!-- release-checklist -->

## Downloads

- **macOS 14 or later:** \`Polyvibe-$version.dmg\`
- **Windows 10 (1809) or later, 64-bit:** \`Polyvibe-windows-x64-setup.exe\`, or \`Polyvibe-windows-x64.zip\`, which needs no installation
- **Linux, Ubuntu 24.04 or equivalent, x86_64:** \`Polyvibe-linux-x86_64.AppImage\`, or \`Polyvibe-linux-x86_64.tar.gz\`

Windows may show a warning. The [code signing policy](https://polyvibe.dev/en/docs/code-signing.html) says which files are signed, how to check a download with its \`.sha256\`, and what to answer. / Windows peut afficher un avertissement : la [politique de signature](https://polyvibe.dev/fr/docs/code-signing.html) dit quels fichiers sont signés, comment vérifier un téléchargement et que répondre.
NOTES
  if ((!signed)); then
    cat <<NOTES

On Windows and Linux, this version does not look for updates: the next one will be on [this page](https://github.com/hadrienl/polyvibe-dev/releases). / Sous Windows et Linux, cette version ne cherche pas de mise à jour : la suivante sera sur [cette page](https://github.com/hadrienl/polyvibe-dev/releases).
NOTES
  fi
}

if ((dry_run)); then
  echo "Dry run: every check passed, nothing is drafted. The files:"
  ls -l "${files[@]}"
  notes
  exit 0
fi

tag="v$version"
releases="repos/$GITHUB_REPOSITORY/releases"
# Drafts included: a second one under the same tag would leave two to choose from.
existing=$(gh api --paginate "$releases" \
  --jq ".[] | select(.tag_name == \"$tag\") | if .draft then \"draft\" else \"published\" end + \" \" + .html_url")
case "$existing" in
  "") ;;
  published*) fail "$tag is already published, and left as it is: ${existing#* }" ;;
  *) fail "$tag already has a draft, left as it is: ${existing#* }. Delete that draft to have it made again." ;;
esac
gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$tag" --jq .ref

body=$(mktemp)
# GitHub's own notes, as `gh release create --generate-notes` asks for them: this creates nothing.
gh api --method POST "$releases/generate-notes" -f tag_name="$tag" --jq .body >"$body"
{ echo; notes; } >>"$body"
# A version with a suffix — 2.0.0-rc.1 — is a release candidate: only the unstable channel sees it.
prerelease=false
if [[ "$version" == *-* ]]; then prerelease=true; fi

# A draft can be published at any moment: until it holds every file its title says not to, and it is
# deleted if they do not all arrive. By its number: this one, and no other.
id=$(gh api --method POST "$releases" -f tag_name="$tag" -f name="Polyvibe $version (incomplete, do not publish)" \
  -F body=@"$body" -F draft=true -F prerelease="$prerelease" --jq .id)
complete=0
withdraw() {
  ((complete)) && return
  echo "draft-release: not every file arrived, the draft is deleted" >&2
  gh api --method DELETE "$releases/$id" \
    || echo "::error::The incomplete draft of $tag is still there: delete it by hand." >&2
}
trap withdraw EXIT
gh release upload "$tag" "${files[@]}" --repo "$GITHUB_REPOSITORY"
arrived=$(gh api --paginate "$releases/$id/assets" --jq '.[] | select(.state == "uploaded") | "\(.name) \(.size)"' | LC_ALL=C sort)
sent=$(for file in "${files[@]}"; do echo "$file $(wc -c <"$file" | tr -d ' ')"; done | LC_ALL=C sort)
[[ "$arrived" == "$sent" ]] || fail "GitHub does not have the files sent: $arrived"
gh api --method PATCH "$releases/$id" -f name="Polyvibe $version" --jq .html_url
complete=1
echo "Draft $tag created. Work through docs/release-checklist.md, then publish it."
