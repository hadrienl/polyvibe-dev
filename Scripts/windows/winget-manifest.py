#!/usr/bin/env python3
"""Writes the WinGet manifest of a version (#516): the four files microsoft/winget-pkgs expects, in
winget/manifests/h/HadrienLanneau/Polyvibe/<version>. It submits nothing: that is the
maintainer's, once the version is final and published (docs/release-checklist.md).

To be run from the folder that holds the installer as published, in files/, after its signature: the
manifest holds its SHA-256. The rest comes from installer.iss, so that both always say the same.

Usage: winget-manifest.py <version>
"""

import hashlib
import pathlib
import re
import sys

IDENTIFIER = "HadrienLanneau.Polyvibe"
SCHEMA = "1.10.0"
SITE = "https://polyvibe.dev"
SOURCE = "https://github.com/hadrienl/polyvibe-dev"
INSTALLER = pathlib.Path("files/Polyvibe-windows-x64-setup.exe")
SCRIPT = pathlib.Path(__file__).resolve().with_name("installer.iss")


def setting(pattern):
    found = re.search(pattern, SCRIPT.read_text("utf-8"), re.M)
    if not found:
        sys.exit(f"Not found in installer.iss: {pattern}")
    return found[1]


def manifest(kind, version, body):
    return (
        f"# yaml-language-server: $schema=https://aka.ms/winget-manifest.{kind}.{SCHEMA}.schema.json\n"
        f"PackageIdentifier: {IDENTIFIER}\nPackageVersion: {version}\n{body}"
        f"ManifestType: {kind}\nManifestVersion: {SCHEMA}\n"
    )


def locale(name, language, summary):
    return (
        f"PackageLocale: {name}\nPublisher: Hadrien Lanneau\nPublisherUrl: {SITE}/\n"
        f"PublisherSupportUrl: {SOURCE}/issues\nPrivacyUrl: {SITE}/{language}/docs/code-signing.html\n"
        f"PackageName: Polyvibe\nPackageUrl: {SITE}/{language}/\nLicense: MIT\n"
        f"LicenseUrl: {SOURCE}/blob/main/LICENSE\nShortDescription: {summary}\n"
    )


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.strip().splitlines()[-1])
    version = sys.argv[1]
    if not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", version):
        sys.exit(f"Not a version: {version}")
    with INSTALLER.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest().upper()
    # Inno Setup names its entry in Windows' list of applications after AppId, whose first brace is
    # doubled in the script.
    product = setting(r"^AppId=\{(\{[0-9A-F-]+\})$") + "_is1"
    minimum = setting(r"^MinVersion=([\d.]+)$")
    address = f"{SOURCE}/releases/download/v{version}/{INSTALLER.name}"
    files = {
        "": manifest("version", version, "DefaultLocale: en-US\n"),
        ".installer": manifest(
            "installer",
            version,
            f"Platform:\n- Windows.Desktop\nMinimumOSVersion: {minimum}.0\nInstallerType: inno\n"
            "Scope: user\nInstallModes:\n- interactive\n- silent\n- silentWithProgress\n"
            f"UpgradeBehavior: install\nProductCode: '{product}'\nInstallers:\n- Architecture: x64\n"
            f"  InstallerUrl: {address}\n  InstallerSha256: {digest}\n",
        ),
        ".locale.en-US": manifest(
            "defaultLocale",
            version,
            locale("en-US", "en", "Run several coding agent sessions side by side, with their terminals.")
            + "Tags:\n- claude-code\n- codex\n- coding-agent\n- terminal\n",
        ),
        ".locale.fr-FR": manifest(
            "locale",
            version,
            locale("fr-FR", "fr", "Menez plusieurs sessions d'agents de code côte à côte, avec leurs terminaux."),
        ),
    }
    folder = pathlib.Path("winget/manifests/h") / IDENTIFIER.replace(".", "/") / version
    folder.mkdir(parents=True, exist_ok=True)
    for suffix, text in files.items():
        # Bytes: the same line ends wherever it runs.
        (folder / f"{IDENTIFIER}{suffix}.yaml").write_bytes(text.encode())
    print(folder)


if __name__ == "__main__":
    main()
