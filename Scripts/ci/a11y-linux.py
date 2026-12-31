"""Polyvibe's accessible tree, screen by screen, as Orca asks for it over AT-SPI, and where Tab goes
(#500). Run by a11y-linux.sh in a session with a display, a window manager and the application;
writes one JSON per screen, judged by a11y-check.py.

Usage: a11y-linux.py <process id> <output folder>
"""

import json
import os
import pathlib
import subprocess
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

PID = int(sys.argv[1])
OUTPUT = pathlib.Path(sys.argv[2])
BUTTON = "push button"
REPORT = pathlib.Path(os.environ["POLYVIBE_CREATION_REPORT"])
STATES = {
    "focused": Atspi.StateType.FOCUSED, "checked": Atspi.StateType.CHECKED,
    "pressed": Atspi.StateType.PRESSED, "selected": Atspi.StateType.SELECTED,
    "expanded": Atspi.StateType.EXPANDED, "expandable": Atspi.StateType.EXPANDABLE,
    "readOnly": Atspi.StateType.READ_ONLY, "editable": Atspi.StateType.EDITABLE,
}


def application():
    desktop = Atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        found = desktop.get_child_at_index(index)
        if found is not None and found.get_process_id() == PID:
            return found
    return None


def describe(node, path=""):
    states = node.get_state_set()
    return {
        "id": node.path, "role": node.get_role_name(), "name": node.get_name() or "",
        "description": node.get_description() or "", "path": path,
        "showing": states.contains(Atspi.StateType.SHOWING),
        "enabled": states.contains(Atspi.StateType.SENSITIVE),
        "focusable": states.contains(Atspi.StateType.FOCUSABLE),
        "states": [name for name, state in STATES.items() if states.contains(state)],
        "attributes": dict(node.get_attributes() or {}),
    }


def walk(window=None):
    """Every element in sight, in reading order."""
    elements, stack = [], [(application(), "")]
    while stack and len(elements) < 20_000:
        node, path = stack.pop()
        try:
            node.clear_cache_single()
            element = describe(node, path)
            children = [node.get_child_at_index(i) for i in range(node.get_child_count())]
        except Exception:  # noqa: BLE001 - gone while it was read
            continue
        if element["role"] not in ("application", "frame", "window") and not element["showing"]:
            continue
        if window is not None and path == "/application" and element["name"] != window:
            continue
        elements.append(element)
        # The title bar's own buttons are GTK's: named by it, and left out of Tab's way.
        if any(c is not None and c.get_name() == "Minimize" for c in children):
            continue
        stack += [(c, path + "/" + element["role"]) for c in reversed(children) if c is not None]
    return elements


def find(name):
    """The element in sight with this name that holds a text."""
    stack = [application()]
    while stack:
        node = stack.pop()
        if node.get_name() == name and node.get_role_name() == "text":
            return node
        stack += [c for c in (node.get_child_at_index(i) for i in range(node.get_child_count())) if c]
    sys.exit(f"FAILED: no text named {name}")


def focused():
    """The element with the keyboard: the deepest one that says it has it."""
    found = [e for e in walk() if "focused" in e["states"]]
    return found[-1] if found else None


def key(*keys):
    subprocess.run(["xdotool", "key", *keys], check=True)


def reach(name, role="text", starts=False):
    """Goes to a control by its name with Tab alone; `starts` when what follows the name changes."""
    met = []
    for _ in range(60):
        element = focused()
        met.append(f"{element['role']} “{element['name']}”" if element is not None else "nothing")
        found = element["name"] if element is not None and element["role"] == role else None
        if found == name or (starts and found is not None and found.startswith(name)):
            print(f"OK: Tab reaches {found}", flush=True)
            return
        key("Tab")
        time.sleep(0.12)
    sys.exit(f"FAILED: Tab does not reach {name}; it met: {', '.join(dict.fromkeys(met))}")


def tabs(limit=90):
    """Presses Tab until the keyboard is back where it started."""
    stops = []
    for _ in range(limit):
        key("Tab")
        time.sleep(0.12)
        element = focused()
        if element is None:
            stops.append({"id": "", "role": "nothing", "name": ""})
            continue
        if stops and element["id"] == stops[0]["id"] and len(stops) > 1:
            return stops, True
        stops.append({k: element[k] for k in ("id", "role", "name")})
    return stops, False


def shot(name):
    subprocess.run(["import", "-window", "root", str(OUTPUT / f"{name}.png")], check=False)


def take(name, window="Polyvibe", with_tabs=True, cut=()):
    screen = {"screen": name, "elements": walk(window), "cut": list(cut)}
    shot(name)
    if with_tabs:
        screen["tabs"], screen["cycled"] = tabs()
    (OUTPUT / f"{name}.json").write_text(json.dumps(screen, indent=1, ensure_ascii=False))
    print(f"taken: {name}, {len(screen['elements'])} elements", flush=True)


def expect(what, condition, seconds=40):
    deadline = time.time() + seconds
    report = None
    while time.time() < deadline:
        try:
            report = json.loads(REPORT.read_text())
            if condition(report):
                if what:
                    print("OK: " + what, flush=True)
                return report
        except (OSError, ValueError):
            pass
        time.sleep(0.1)
    shot("failed")
    sys.exit(f"FAILED: {what}\n{report}")


def ask(line):
    """Gives the application a command, once it has taken the one before: there is one file."""
    command = REPORT.with_name(REPORT.name + ".command")
    deadline = time.time() + 20
    while command.exists():
        if time.time() > deadline:
            sys.exit(f"FAILED: a command is not read, before: {line}")
        time.sleep(0.05)
    part = REPORT.with_name(REPORT.name + ".part")
    part.write_text(line)
    part.rename(command)


def conversation():
    """An answer read by its text, and a fold opened by the keyboard alone."""
    ask("sample 8")
    time.sleep(1)
    take("conversation", with_tabs=False)
    page = find("Conversation")
    count = Atspi.Text.get_character_count(page)
    text = Atspi.Text.get_text(page, 0, count)
    for sentence in ("can you check the parser?", "no longer crashes on an empty file"):
        if sentence not in text:
            sys.exit(f"FAILED: the conversation is not read: {sentence}\n{text[:2000]}")
    print("OK: the answer is read", flush=True)
    reach("Conversation")
    key("ctrl+Home")
    for _ in range(12):
        key("Return")
        time.sleep(0.4)
        page.clear_cache_single()
        if Atspi.Text.get_character_count(page) > count:
            print("OK: Return opens the fold under the caret", flush=True)
            return
        key("Down")
    shot("failed")
    sys.exit("FAILED: Return opened no fold")


def settings(window, with_tabs):
    """Every page of the settings, the first one with its Tab stops when asked."""
    pages = json.loads(REPORT.read_text())["settingsPages"]
    for page in range(40):
        if page >= pages:
            return
        ask(f"settings {page}")
        time.sleep(3 if page == 0 else 1.5)
        ask(f"cut {page}")
        report = expect(
            f"the titles of page {page} are looked at", lambda r, n=page: r["cutNumber"] == n, 10)
        take(f"settings-{page:02}", window=window, with_tabs=with_tabs and page == 0,
             cut=report["cutTitles"])
    sys.exit(f"FAILED: {pages} pages of settings")


def translated():
    """The screens a translation can break: the window, the draft and every page of the settings."""
    time.sleep(1)
    take("main", with_tabs=False)
    key("ctrl+shift+n")
    expect("the draft opens", lambda r: r["stage"] == "draft")
    time.sleep(0.5)
    take("draft", with_tabs=False)
    settings(window=None, with_tabs=False)


def requests():
    """A request that waits: in the palette, then on its button, the sidebar folded (#922)."""
    ask("ask Reader")
    expect("the request is in the palette", lambda r: r["cards"] == ["Reader"])
    time.sleep(1)
    take("palette", with_tabs=False)
    key("alt+shift+0")
    expect("a button says it, the sidebar folded",
           lambda r: not r["sidebarShown"] and r["requestsButton"] == "Pending requests: 1")
    reach("Pending requests: 1", "push button")
    take("requests-button", with_tabs=False)
    key("Return")
    expect("it shows the palette", lambda r: r["sidebarShown"] and not r["requestsButton"])


def main():
    expect("the sessions are shown", lambda r: r["sessions"] and r["active"], 90)
    if "A11Y_LANGUAGE" in os.environ:
        return translated()
    if "A11Y_FIELDS" in os.environ:
        import fields_linux
        return fields_linux.run(sys.modules[__name__])
    if "A11Y_CHILDREN" in os.environ:
        import children_linux
        return children_linux.run(sys.modules[__name__])
    contrast = os.environ.get("A11Y_CONTRAST") == "1"
    expect(
        "the contrast and the text's size are the desktop's",
        lambda r: r["increasedContrast"] == contrast and r["textScale"] == (1.5 if contrast else 1))
    time.sleep(2)
    take("main")

    key("ctrl+shift+n")
    expect("the draft opens", lambda r: r["stage"] == "draft" and r["promptFocused"])
    ask(f"folder {os.environ['A11Y_PROJECT']}")
    subprocess.run(["xdotool", "type", "--delay", "30", "Reader"], check=True)
    expect("it can be created", lambda r: r["prompt"] == "Reader" and r["canCreate"])
    take("draft")
    key("ctrl+shift+n")
    # The report is written four times a second: it may still tell of Tab's last stops.
    time.sleep(0.7)
    expect("the prompt has the keyboard again", lambda r: r["promptFocused"])
    key("Return")
    expect(
        "the session runs", lambda r: r["selected"] == "Reader" and "Reader" in r["listening"])
    time.sleep(1)
    take("session")
    reach("Message to Mock Agent")
    subprocess.run(["xdotool", "type", "--delay", "30", "Thank you"], check=True)
    expect("the reply is written", lambda r: r["composerDraft"] == "Thank you")
    key("Return")
    expect("the agent has the reply", lambda r: "Thank you" in r["echoes"])
    # The field grows with the text's size, to its limit, and never over its buttons (#892).
    ask("compose 5000")
    expect(
        "a very long message scrolls in its field",
        lambda r: len(r["composerText"]) == 5000 and r["composerRoom"] >= 40 and r["composerCaret"]
        and 170 <= r["composerHeight"] / r["textScale"] <= 181)
    shot("long-message")
    ask("compose 0")
    expect("the field is empty again", lambda r: not r["composerText"])
    reach("Quotas, no figure yet", BUTTON)
    key("Return")
    expect("the quotas open", lambda r: r["quotasOpen"])
    time.sleep(1)
    take("quotas", with_tabs=False)
    key("Escape")
    expect("the quotas close", lambda r: not r["quotasOpen"])
    # The aside (#921): its button, its field and its answer, all named.
    reach("Aside", BUTTON)
    key("Return")
    expect("the aside opens", lambda r: r["aside"]["open"] and r["aside"]["hasKeyboard"])
    reach("Question to the aside")
    subprocess.run(["xdotool", "type", "--delay", "30", "Is it safe"], check=True)
    expect("the question is written", lambda r: r["aside"]["field"] == "Is it safe")
    key("Return")
    expect(
        "the aside answers",
        lambda r: len(r["aside"]["messages"]) == 2 and not r["aside"]["answering"])
    time.sleep(1)
    take("aside", with_tabs=False)
    key("Escape")
    expect("the aside closes", lambda r: not r["aside"]["open"])
    reach("Show Web View", BUTTON)
    # The usage goes from "0 min" to "< 1 min" when it is counted again, every thirty seconds.
    for name, screen in (("Usage, ", "usage"), ("Session Notes, Empty", "notes")):
        reach(name, BUTTON, starts=screen == "usage")
        key("Return")
        time.sleep(1)
        take(screen, with_tabs=False)
        key("Escape")
        time.sleep(0.5)

    key("ctrl+shift+p")
    expect("Open Quickly opens", lambda r: r["stage"] == "quickOpen" and r["quickFocused"])
    subprocess.run(["xdotool", "type", "--delay", "30", "Session"], check=True)
    expect("it finds", lambda r: r["quickRows"])
    take("quick-open", with_tabs=False)
    key("Return")
    expect("it goes to the session", lambda r: r["stage"] == "none" and r["selected"] != "Reader")

    requests()

    ask("announce Heard by Orca")
    expect("it is announced", lambda r: r["announced"] == "Heard by Orca")
    log = OUTPUT / "announcements.log"
    deadline = time.time() + 10
    while "Heard by Orca" not in log.read_text() and time.time() < deadline:
        time.sleep(0.2)
    if "Heard by Orca" not in log.read_text():
        sys.exit("FAILED: the announcement did not reach the accessibility bus")
    print("OK: the announcement reached the accessibility bus", flush=True)

    conversation()

    settings(window="Settings", with_tabs=True)


main()
