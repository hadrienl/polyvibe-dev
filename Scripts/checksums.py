#!/usr/bin/env python3
"""Writes `<file>.sha256` beside each file of a release (#514), as release.sh does for the Mac's.

In sha256sum's format, the name without its folder: `sha256sum --check <file>.sha256` reads it on
Linux. To be run last, on the files as they are published: signing one changes its sum.

Usage: checksums.py <file>...
"""

import hashlib
import pathlib
import sys


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__.strip().splitlines()[-1])
    for path in map(pathlib.Path, sys.argv[1:]):
        with path.open("rb") as file:
            line = f"{hashlib.file_digest(file, 'sha256').hexdigest()}  {path.name}\n"
        # Bytes: Windows would write its own line ends, which sha256sum takes for part of the name.
        path.with_name(path.name + ".sha256").write_bytes(line.encode())
        print(line, end="")


if __name__ == "__main__":
    main()
