#!/usr/bin/env python3
"""Signs an update of Windows or Linux and writes what the feed says of it (#515): the counterpart of
the end of Scripts/release.sh for the Mac. The key is a pair of Ed25519 of its own, in Sparkle's
format: 32 bytes in base 64 each. The private one is never written by this repository nor printed.

    sign-desktop-update.py keys <folder>
        Makes a pair: <folder>/private-key.txt, readable by its owner alone, and public-key.txt.
        The packages carry the public one (POLYVIBE_UPDATE_PUBLIC_KEY, read by package.ps1 and
        package.sh); a release signs with the private one.

    sign-desktop-update.py sign <windows-x64|linux-x86_64> <archive> <version> <build> <output folder>
        Reads DESKTOP_UPDATE_ED_PRIVATE_KEY and POLYVIBE_UPDATE_PUBLIC_KEY from the environment, and
        writes <output folder>/Polyvibe-<version>-<platform>.update.json, to publish in the release
        beside the archive. Refuses a pair whose halves do not match: every copy would refuse the
        update.

On Windows the signature is the installer's, as WinSparkle checks it. On Linux it is that of a
statement of the AppImage's version, build, protocol, length and SHA-256 (UpdateFeed.Item.statement).
Needs openssl 3 or later. Standard library only.
"""

import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

REPOSITORY = pathlib.Path(__file__).resolve().parent.parent
WIRE = REPOSITORY / "Packages/VibeManagerKit/Sources/VibeTerminal/TerminalHostWire.swift"
# The headers of DER before 32 bytes of Ed25519: PKCS #8 for a private key, SPKI for a public one.
PRIVATE = bytes.fromhex("302e020100300506032b657004220420")
PUBLIC = bytes.fromhex("302a300506032b6570032100")


def openssl(*arguments):
    done = subprocess.run(["openssl", *map(str, arguments)], capture_output=True)
    if done.returncode != 0:
        sys.exit(f"openssl {arguments[0]}: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout


def key(name):
    try:
        value = base64.b64decode(os.environ.get(name, "").strip(), validate=True)
    except ValueError:
        value = b""
    if len(value) != 32:
        sys.exit(f"{name} is not a key: 32 bytes in base 64 are expected")
    return value


def write_private(path, data):
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "wb") as file:
        file.write(data)


def make_keys(folder):
    folder.mkdir(parents=True, exist_ok=True)
    der = openssl("genpkey", "-algorithm", "ed25519", "-outform", "DER")
    with tempfile.TemporaryDirectory() as work:
        private = pathlib.Path(work) / "key.der"
        write_private(private, der)
        public = openssl("pkey", "-inform", "DER", "-in", private, "-pubout", "-outform", "DER")
    write_private(folder / "private-key.txt", base64.b64encode(der[-32:]))
    (folder / "public-key.txt").write_bytes(base64.b64encode(public[-32:]))


def signature(path, private, public):
    with tempfile.TemporaryDirectory() as work:
        work = pathlib.Path(work)
        write_private(work / "private.der", PRIVATE + private)
        (work / "public.der").write_bytes(PUBLIC + public)
        openssl(
            "pkeyutl", "-sign", "-rawin", "-keyform", "DER", "-inkey", work / "private.der",
            "-in", path, "-out", work / "signature",
        )
        # As a copy of Polyvibe will check it, with the key it carries.
        openssl(
            "pkeyutl", "-verify", "-rawin", "-pubin", "-keyform", "DER", "-inkey",
            work / "public.der", "-in", path, "-sigfile", work / "signature",
        )
        return base64.b64encode((work / "signature").read_bytes()).decode()


def sign(platform, archive, version, build, output):
    if platform not in ("windows-x64", "linux-x86_64"):
        sys.exit(f"Not a platform: {platform}")
    if not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?", version) or not re.fullmatch(
        r"\d+(\.\d+)*", build
    ):
        sys.exit(f"Not a version: {version} ({build})")
    protocol = re.search(r"^ *static let protocolVersion = (\d+)$", WIRE.read_text("utf-8"), re.M)
    if not protocol:
        sys.exit("The terminal host's protocol version was not found")
    private, public = key("DESKTOP_UPDATE_ED_PRIVATE_KEY"), key("POLYVIBE_UPDATE_PUBLIC_KEY")
    digest = hashlib.sha256()
    with archive.open("rb") as file:
        while part := file.read(1 << 20):
            digest.update(part)
    item = {
        "version": version,
        "build": build,
        "platform": platform,
        "archive": archive.name,
        "length": archive.stat().st_size,
        "sha256": digest.hexdigest(),
        "hostProtocol": int(protocol[1]),
    }
    if platform == "windows-x64":
        item["edSignature"] = signature(archive, private, public)
    else:
        statement = (
            f"polyvibe-update 1\nplatform {platform}\nversion {version}\nbuild {build}\n"
            f"hostProtocol {item['hostProtocol']}\nlength {item['length']}\nsha256 {item['sha256']}\n"
        )
        with tempfile.TemporaryDirectory() as work:
            path = pathlib.Path(work) / "statement"
            path.write_bytes(statement.encode())
            item["edSignature"] = signature(path, private, public)
    output.mkdir(parents=True, exist_ok=True)
    path = output / f"Polyvibe-{version}-{platform}.update.json"
    path.write_text(json.dumps(item) + "\n", encoding="utf-8")
    print(path)


def main():
    arguments = sys.argv[1:]
    if len(arguments) == 2 and arguments[0] == "keys":
        make_keys(pathlib.Path(arguments[1]))
    elif len(arguments) == 6 and arguments[0] == "sign":
        platform, archive, version, build, output = arguments[1:]
        sign(platform, pathlib.Path(archive), version, build, pathlib.Path(output))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
