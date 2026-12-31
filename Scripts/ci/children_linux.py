"""A coordinator's children in the sidebar (#914), run by a11y-linux.py with A11Y_CHILDREN=1: folded and
unfolded by a real click on their count, by the keyboard and as Orca presses a button, then again and
again while its agent creates others; a child that waits for the user, told by the folded row.
"""

import json
import os
import pathlib
import sys
import time

from gi.repository import Atspi


def run(proof):
    def names(report):
        return [row["name"] for row in report["sidebar"]]

    def coordinator(report):
        return report["sidebar"][0]

    def elements(*roles):
        """What is in sight with one of these roles, each with its role."""
        found, stack = [], [proof.application()]
        while stack:
            node = stack.pop()
            try:
                node.clear_cache_single()
                states = node.get_state_set()
                role = node.get_role_name()
                if role in roles and states.contains(Atspi.StateType.SHOWING):
                    found.append((role, node.get_name() or "", node))
                stack += [c for c in (
                    node.get_child_at_index(i) for i in range(node.get_child_count())) if c]
            except Exception:  # noqa: BLE001 - gone while it was read
                continue
        return found

    def told(action, state, count, below=0):
        """What Orca is given: the row's label, the button's, and the rows left in the list, of which
        `below` can be under its edge."""
        said, rows, reads = [], [], 0
        deadline = time.time() + 60
        # Read in one go, and more than once: the first read after many folds can be a long one,
        # of which what changed meanwhile is missing.
        while time.time() < deadline or reads < 4:
            reads += 1
            read = elements("list item", "push button", "button")
            rows = [name for role, name, _ in read
                    if role == "list item" and name.startswith(("Session ", "Added ", "Asker"))]
            said = [name for role, name, _ in read if role != "list item"]
            first = next((name for name in rows if name.startswith("Session 1,")), "")
            if action in said and first.endswith(", " + state) \
                    and count - below <= len(rows) <= count and len(set(rows)) == len(rows):
                print(f"OK: a screen reader is given “{first}” and “{action}”", flush=True)
                return
            time.sleep(0.3)
        proof.shot("failed")
        sys.exit(f"FAILED: no “{action}” or “{state}” for {count} rows, {reads} reads: {rows} {said}")

    def click(times=1, right=0, down=0):
        """On the count, or beside it, once the list has its layout: the same place twice."""
        places = []
        while len(places) < 2 or places[-1] != places[-2] or not places[-1]:
            if len(places) == 40:
                proof.shot("failed")
                sys.exit(f"FAILED: the count has no place: {places}")
            time.sleep(0.4)
            places.append(proof.expect(None, lambda r: True)["childrenPoint"])
        x, y = places[-1][0] + right, places[-1][1] + down
        # The first one: a tooltip is a window of this name too, made later.
        windows = proof.subprocess.run(
            ["xdotool", "search", "--onlyvisible", "--name", "^Polyvibe$"],
            check=True, capture_output=True, text=True).stdout.split()
        proof.subprocess.run(
            ["xdotool", "mousemove", "--window", min(windows, key=int), str(round(x)), str(round(y)),
             "click", "--repeat", str(times), "--delay", "60", "1"], check=True)

    def create(name, start):
        folder = pathlib.Path(os.environ["A11Y_PROJECT"]) / name
        folder.mkdir()
        proof.ask("coordinate session_create " + json.dumps({
            "name": name, "folder": str(folder), "mission": "Wait.", "agent": "mock",
            "start": start}))

    folded, shown = ["Session 1", "Session 4"], [f"Session {n}" for n in range(1, 5)]
    proof.expect(
        "the children are shown under their coordinator",
        lambda r: names(r) == shown and coordinator(r)["expanded"])
    time.sleep(1)
    proof.shot("unfolded")
    told("Hide Children", "Expanded", 4)

    proof.ask("select Session 4")
    proof.expect("another session is on screen", lambda r: r["selected"] == "Session 4")
    click()
    proof.expect(
        "a click on their count folds them, and selects nothing",
        lambda r: names(r) == folded and r["selected"] == "Session 4")
    time.sleep(1)
    proof.shot("folded")
    told("Show Children", "Collapsed", 2)
    click(times=3)
    time.sleep(1)
    proof.expect(
        "three quick clicks end unfolded, and do not open the session",
        lambda r: names(r) == shown and r["selected"] == "Session 4")
    click()
    proof.expect("one more folds", lambda r: names(r) == folded)

    # The keyboard, on the coordinator's row. A letter clicked first: the name, away from the count.
    click(right=60, down=-34)
    proof.expect("a click beside the count selects the row", lambda r: r["selected"] == "Session 1")
    proof.reach("Session 1, ", "list item", starts=True)
    proof.key("Right")
    proof.expect("Right shows them", lambda r: names(r) == shown)
    proof.key("Left")
    proof.expect("Left folds them", lambda r: names(r) == folded)
    # Its menu: each entry has a name, and Escape gives the keyboard back to the row (#896).
    time.sleep(1)
    proof.key("shift+F10")
    time.sleep(1.5)
    proof.shot("menu")
    entries = [name for _, name, _ in elements("menu item", "check menu item", "radio menu item")]
    if "Show Children" not in entries or not all(entries):
        sys.exit(f"FAILED: the entries of the row's menu have no name: {entries}")
    print(f"OK: a screen reader is given the entries of the row's menu: {entries}", flush=True)
    proof.key("Escape")
    time.sleep(1)
    row = proof.focused()
    if row is None or row["role"] != "list item" or not row["name"].startswith("Session 1, "):
        proof.shot("failed")
        sys.exit(f"FAILED: Escape in the row's menu gives the keyboard to {row}")
    print("OK: Escape in the row's menu gives the keyboard back to the row", flush=True)
    # The last but one is chosen, from the first.
    proof.key("shift+F10")
    time.sleep(1.5)
    proof.key("Up", "Up", "Return")
    proof.expect("Show Children in the row's menu shows them", lambda r: names(r) == shown)
    time.sleep(1)
    click()
    proof.expect("folded again by a click", lambda r: names(r) == folded)

    # As Orca presses it.
    button = next(node for _, name, node in elements("push button", "button")
                  if name == "Show Children")
    Atspi.Action.do_action(button, 0)
    proof.expect("a screen reader's press shows them", lambda r: names(r) == shown)

    # The keyboard on a child folded away goes to its coordinator, whose Right shows them again.
    click(right=60, down=-34)
    time.sleep(0.5)
    proof.key("Down")
    proof.expect(
        "Down goes to the first child", lambda r: r["selected"] == "Session 2")
    click()
    proof.expect("folded under the keyboard", lambda r: names(r) == folded)
    time.sleep(0.5)
    proof.key("Right")
    proof.expect("the coordinator has the keyboard", lambda r: names(r) == shown)

    # Again and again, while children are created under it.
    click(right=60, down=-34)
    time.sleep(0.5)
    added = 6
    for number in range(1, added + 1):
        create(f"Added {number}", start=False)
        for _ in range(8):
            proof.key("Left", "Right")
            time.sleep(0.05)
    proof.expect(
        "the children created meanwhile are all there",
        lambda r: len(names(r)) == 4 + added and len(set(names(r))) == 4 + added
        and coordinator(r)["children"].startswith(f"{2 + added} "), 60)
    # The last row, Session 4, does not fit under them.
    told("Hide Children", "Expanded", 4 + added, below=1)
    time.sleep(1)
    proof.shot("added")

    # One that waits for the user, under a folded coordinator.
    proof.key("Left")
    proof.expect("folded again", lambda r: names(r) == folded)
    create("Asker", start=True)
    proof.expect("a child runs, still folded",
                 lambda r: "Asker" in r["listening"] and names(r) == folded, 60)
    proof.ask("ask Asker")
    proof.expect("the folded row says that a child waits",
                 lambda r: "Asker" in r["waiting"] and coordinator(r)["children"] == "1 needs you")
    time.sleep(1)
    proof.shot("needs-you")
    told("Show Children", "Collapsed", 2)
