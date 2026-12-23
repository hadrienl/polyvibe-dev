"""Judges the accessible trees a11y-linux.py and a11y-windows.ps1 took of Polyvibe's screens (#500):
what a screen reader would be given, and what the keyboard reaches.

Every control in sight must have a name with a letter or a digit in it, and not one that starts or
ends with a mark drawn for the eye; Tab must go through more than one control and come back to the
first, reaching every kind of control the screen shows. A button's title drawn with an ellipsis for
want of room is a problem: the tree has it whole, so the application tells of it (Linux only).

With A11Y_LANGUAGE and A11Y_CATALOGS (the folder of the compiled catalogs), a text in sight that is a
sentence of the catalogs left in English is a problem too.

Usage: a11y-check.py <folder of *.json> [--report-only]
"""

import json
import os
import pathlib
import sys

# Both systems' names for what the user acts on: AT-SPI's roles, UI Automation's control types.
CONTROLS = {
    "button", "push button", "toggle button", "check box", "combo box", "entry", "text",
    "password text", "link", "list item", "menu item", "check menu item", "radio button",
    "slider", "spin button", "page tab", "terminal", "document text", "text box", "switch",
    "Button", "SplitButton", "CheckBox", "ComboBox", "Edit", "Hyperlink", "ListItem", "MenuItem",
    "RadioButton", "Slider", "Spinner", "TabItem", "Document",
}
MARKS = set("▾▸▴✓✕×•●○☑☐›‹■−+🎙🔊🔇🔒")


def untranslated():
    """The English sentences that read otherwise in the language of the run."""
    language, folder = os.environ.get("A11Y_LANGUAGE"), os.environ.get("A11Y_CATALOGS")
    if not language or not folder:
        return set()
    left, same = set(), set()
    files = list(pathlib.Path(folder).glob(f"Vibe*.{language}.json"))
    if not files:
        sys.exit(f"no catalog in {language} in {folder}")
    for file in files:
        for key, text in json.loads(file.read_text(encoding="utf-8")).items():
            if "%" not in key and isinstance(text, str):
                (left if text != key else same).add(key)
                # "Red" is a colour in English and a network in Spanish.
                same.add(text)
    return left - same


ENGLISH = untranslated()


def problems(screen):
    for title in screen.get("cut", ()):
        yield f"drawn cut: {title!r}"
    for element in screen["elements"]:
        for text in (element.get("name"), element.get("description")):
            if text in ENGLISH:
                yield f"left in English: {element['role']} {text!r}"
    for element in screen["elements"]:
        if element["role"] not in CONTROLS or not element.get("showing", True):
            continue
        name = (element.get("name") or "").strip()
        where = f"{element['role']} {name!r} {element.get('path', '')}"
        if not any(character.isalnum() for character in name):
            yield f"no name: {where}"
        elif name[0] in MARKS or name[-1] in MARKS:
            yield f"a mark in the name: {where}"
    stops = screen.get("tabs")
    if stops is None:
        return
    if not screen.get("cycled"):
        yield f"Tab does not come back after {len(stops)} stops"
    reached = {stop["id"] for stop in stops}
    # What Tab reaches and the tree does not hold: a walk of the window stops before its end.
    held = {element["id"] for element in screen["elements"]}
    for stop in stops:
        if stop["role"] in CONTROLS and stop["id"] not in held:
            yield f"not in the tree, reached by Tab: {stop['role']} {stop['name']!r}"
    for element in screen["elements"]:
        if (
            element["role"] in CONTROLS
            and element.get("showing", True)
            and element.get("enabled")
            and element.get("focusable")
            and element["role"] not in ("list item", "ListItem", "MenuItem", "menu item")
            and element["id"] not in reached
        ):
            yield f"Tab never reaches: {element['role']} {element.get('name')!r}"


def main():
    folder = pathlib.Path(sys.argv[1])
    failed = 0
    files = sorted(folder.glob("*.json"))
    if not files:
        sys.exit("no tree was taken")
    for file in files:
        screen = json.loads(file.read_text(encoding="utf-8-sig"))
        found = list(dict.fromkeys(problems(screen)))
        if not any(e["role"] in CONTROLS for e in screen["elements"]):
            found.append("no control in the tree")
        failed += len(found)
        stops = screen.get("tabs")
        print(f"== {file.stem}: {len(screen['elements'])} elements"
              + (f", {len(stops)} stops of Tab" if stops is not None else ""))
        if stops:
            print("   Tab: " + " > ".join(f"{s['role']} {s['name']!r}" for s in stops))
        for problem in found:
            print("   PROBLEM " + problem)
    print(f"{failed} problem(s)")
    if failed and "--report-only" not in sys.argv:
        sys.exit(1)


if __name__ == "__main__":
    # The runner of Windows prints in its own code page otherwise.
    sys.stdout.reconfigure(encoding="utf-8")
    main()
