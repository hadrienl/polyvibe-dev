#!/usr/bin/env python3

"""The package's string catalogs, compiled for Windows and Linux (#483).

Foundation has no string catalogs outside Apple's platforms, so `VibeLocalizationCompat` reads its
strings from JSON files instead, one per target and language:

  Scripts/compile-xcstrings.py Packages/VibeManagerKit/Sources <resources folder>

writes `<Target>.<language>.json` for each `<Target>/Localizable.xcstrings` (a catalog with another
name, `<Table>.xcstrings`, gives `<Target>.<Table>.<language>.json`). Each file maps a key to its
text, or to its plural variants (`{"one": "%lld file", "other": "%lld files"}`) when the language
varies by plural. A language's file holds every string that has a value in it; a string absent from
it falls back to English, then to the key, as on the Mac. The resources folder is the one next to
the executable: the build's bin path for the tests. Both folders must be inside the current one.
Standard library only.
"""

import json
import os
import sys
from pathlib import Path


def entry(localization):
    """The text of one string in one language, or its plural variants; None if it has neither."""
    unit = localization.get("stringUnit")
    if unit is not None and "value" in unit:
        return unit["value"]
    plural = localization.get("variations", {}).get("plural")
    if plural is not None:
        forms = {
            category: variant["stringUnit"]["value"]
            for category, variant in plural.items()
            if "value" in variant.get("stringUnit", {})
        }
        return forms or None
    return None


def compile_catalog(catalog):
    """{language: {key: text or plural variants}} for one catalog."""
    with open(catalog, encoding="utf-8") as file:
        strings = json.load(file)["strings"]
    tables = {}
    for key, string in strings.items():
        if string.get("shouldTranslate") is False:
            continue
        for language, localization in string.get("localizations", {}).items():
            value = entry(localization)
            if value is not None:
                tables.setdefault(language, {})[key] = value
    return tables


def confined(argument):
    """The folder an argument names, resolved; None when it is outside the current folder, where
    the script has nothing to read nor to write."""
    base = os.path.realpath(os.getcwd())
    path = os.path.realpath(os.path.join(base, argument))
    if os.path.commonpath([base, path]) != base:
        return None
    return Path(path)


def main(arguments):
    if len(arguments) != 2:
        print(f"usage: {Path(__file__).name} <Sources folder> <output folder>", file=sys.stderr)
        return 2
    sources, output = (confined(argument) for argument in arguments)
    if sources is None or output is None:
        print("Both folders must be inside the current folder.", file=sys.stderr)
        return 2
    catalogs = sorted(sources.glob("*/*.xcstrings"))
    if not catalogs:
        print(f"No string catalog found in {sources}.", file=sys.stderr)
        return 1
    output.mkdir(parents=True, exist_ok=True)
    # A language or a catalog removed since the last run leaves no file behind to be offered.
    for target in {catalog.parent.name for catalog in catalogs}:
        for stale in output.glob(f"{target}.*.json"):
            stale.unlink()
    written = 0
    for catalog in catalogs:
        target = catalog.parent.name
        table = catalog.stem
        prefix = target if table == "Localizable" else f"{target}.{table}"
        for language, strings in sorted(compile_catalog(catalog).items()):
            path = output / f"{prefix}.{language}.json"
            # Written aside then renamed: an application reading it meanwhile never sees half a file.
            partial = path.with_suffix(".json.partial")
            with open(partial, "w", encoding="utf-8") as file:
                json.dump(strings, file, ensure_ascii=False, sort_keys=True, indent=0)
            os.replace(partial, path)
            written += 1
    print(f"Compiled {len(catalogs)} catalog(s) into {written} file(s) in {output}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
