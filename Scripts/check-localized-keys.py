#!/usr/bin/env python3

"""Every sentence the package's code asks a translation of has one in a catalog (#500).

Xcode adds to the catalogs the strings of what it builds, the Mac's: a sentence written for Windows
and Linux alone, or in a module whose catalog was not saved, stays in English everywhere without a
word. A literal followed by `bundle: .module` must be in its own module's catalog, another one in
any of them. An interpolation stands for any argument. Run by `Scripts/ci.sh`. Standard library only.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "Packages/VibeManagerKit/Sources"
LITERAL = re.compile(
    r"(?:String\(\s*localized:|LocalizedStringResource\()\s*"
    r'("""(?:.|\n)*?"""|"(?:\\\((?:[^()]|\([^()]*\))*\)|\\.|[^"\\])*")'
)
NESTED = r"\((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*\)"
ARGUMENT = "\0"


def key_of_literal(literal):
    """A literal of Swift as its key, each interpolation replaced by ARGUMENT."""
    if literal.startswith('"""'):
        lines = literal[3:-3].split("\n")[1:]
        indentation = len(lines[-1])
        text = "\n".join(line[indentation:] for line in lines[:-1]).replace("\\\n", "")
    else:
        text = literal[1:-1]
    text = re.sub(r"(?<!\\)\\" + NESTED, ARGUMENT, text)
    escapes = {"n": "\n", "t": "\t"}
    return re.sub(r"\\(.)", lambda found: escapes.get(found[1], found[1]), text)


def key_of_catalog(key):
    return re.sub(r"%(?:\d+\$)?(?:lld|llu|@|lf|d|\.\d+f)", ARGUMENT, key).replace("%%", "%")


def main():
    catalogs = {}
    for catalog in ROOT.glob("*/Localizable.xcstrings"):
        strings = json.loads(catalog.read_text(encoding="utf-8"))["strings"]
        catalogs[catalog.parent.name] = {key_of_catalog(key) for key in strings}
    everywhere = set().union(*catalogs.values())
    read = missing = 0
    for source in sorted(ROOT.glob("**/*.swift")):
        module = source.relative_to(ROOT).parts[0]
        if module not in catalogs:
            continue
        text = source.read_text(encoding="utf-8")
        for found in LITERAL.finditer(text):
            key = key_of_literal(found[1])
            if not re.search("[A-Za-z]", key):
                continue
            read += 1
            own = re.match(r"\s*,\s*bundle: \.module\b", text[found.end():])
            if key not in (catalogs[module] if own else everywhere):
                missing += 1
                line = text.count("\n", 0, found.start()) + 1
                shown = key.replace(ARGUMENT, "…")
                print(f"{source.relative_to(ROOT)}:{line}: in no catalog: {shown!r}", file=sys.stderr)
    if not read:
        sys.exit("No localized string found.")
    if missing:
        sys.exit(f"{missing} sentence(s) would stay in English.")
    print(f"Every localized sentence of the code is in a catalog ({read} read).")


main()
