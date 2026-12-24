#!/usr/bin/env python3
"""Signs the update of a release for Windows or Linux with sign-desktop-update.py, when there is a key
(#516). A release goes out without one as well: its packages then look for no update, and say so.

Nothing is written without POLYVIBE_UPDATE_PUBLIC_KEY nor DESKTOP_UPDATE_ED_PRIVATE_KEY. One without
the other is a mistake, and fails: the packages would wait for updates nobody signs, or carry no key to
check them with. So does a package that does not carry the public key the update is signed for.

To be run from the folder that holds the package, Polyvibe-<platform>, and the release's files, in
files/: the item is written there. The version and the build are the package's own.

Usage: sign-release-update.py <windows-x64|linux-x86_64>
"""

import os
import pathlib
import plistlib
import subprocess
import sys

NAMES = ("POLYVIBE_UPDATE_PUBLIC_KEY", "DESKTOP_UPDATE_ED_PRIVATE_KEY")
ARCHIVES = (
    ("windows-x64", "Polyvibe-windows-x64-setup.exe"),
    ("linux-x86_64", "Polyvibe-linux-x86_64.AppImage"),
)
# "Re-run failed jobs" would leave out the builds, which succeeded without the key.
AGAIN = "Once the settings are right, run the jobs 'Windows, build' and 'Linux, build' again."


def main():
    asked = [pair for pair in ARCHIVES if sys.argv[1:] == [pair[0]]]
    if not asked:
        sys.exit(__doc__.strip().splitlines()[-1])
    platform, archive = asked[0]
    package = plistlib.loads(pathlib.Path(f"Polyvibe-{platform}/Info.plist").read_bytes())
    given = [name for name in NAMES if os.environ.get(name, "").strip()]
    carried = package.get("SUPublicEDKey", "")
    if len(given) == 1:
        sys.exit(f"Only {given[0]} is set: an update needs both {' and '.join(NAMES)}. {AGAIN}")
    if carried != os.environ.get(NAMES[0], "").strip():
        sys.exit(f"The package does not carry the public key of this release. {AGAIN}")
    if not given:
        print(f"::notice title=No update::There is no update key: {platform} looks for no update (#516).")
        return
    signer = pathlib.Path(__file__).resolve().with_name("sign-desktop-update.py")
    version, build = package["CFBundleShortVersionString"], package["CFBundleVersion"]
    command = [sys.executable, str(signer), "sign", platform, f"files/{archive}", version, build, "files"]
    sys.exit(subprocess.run(command).returncode)


if __name__ == "__main__":
    main()
