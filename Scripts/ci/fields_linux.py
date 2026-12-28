"""What Polyvibe's fields do of what is typed in them (#887), run by a11y-linux.py with A11Y_FIELDS=1:
real keys, one by one then fast, in the middle of the text, over a selection, pasted, undone, on
several lines, with a dead key. After each step the text and the caret are read from the widget over
AT-SPI, at once and once the window has settled: a field written over by its own window loses either.
"""

import subprocess
import sys
import time

from gi.repository import Atspi


def run(proof):
    failures = []
    # In milliseconds: by default an answer later than 0.8 s, on a busy machine, ends the journey.
    Atspi.set_timeout(10000, 15000)

    def focused():
        """The text that has the keyboard."""
        found, stack = None, [proof.application()]
        while stack:
            node = stack.pop()
            try:
                node.clear_cache_single()
                if (node.get_state_set().contains(Atspi.StateType.FOCUSED)
                        and node.get_role_name() == "text"):
                    found = node
                stack += [c for c in (
                    node.get_child_at_index(i) for i in range(node.get_child_count())) if c]
            except Exception:  # noqa: BLE001 - gone while it was read
                continue
        return found

    def shown(node):
        """The text with its caret, "a|b", or its selection, "a[b]c"."""
        node.clear_cache_single()
        text = Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node))
        if Atspi.Text.get_n_selections(node) > 0:
            chosen = Atspi.Text.get_selection(node, 0)
            start, end = sorted((chosen.start_offset, chosen.end_offset))
            if start != end:
                return f"{text[:start]}[{text[start:end]}]{text[end:]}"
        caret = Atspi.Text.get_caret_offset(node)
        return f"{text[:caret]}|{text[caret:]}"

    def write(text, delay=5):
        subprocess.run(["xdotool", "type", "--delay", str(delay), text], check=True)

    def keys(*names):
        subprocess.run(["xdotool", "key", "--delay", "40", *names], check=True)

    def field(name, lines=None, model=None):
        """`lines`: the key that starts a line. `model`: where the report has the model's text."""
        node = focused()
        if node is None:
            failures.append(f"{name}: no text has the keyboard")
            return
        keys("ctrl+a", "Delete")
        steps = [
            ("typed one by one", lambda: write("one three", 130), "one three|"),
            ("the caret moved", lambda: keys(*["Left"] * 5), "one |three"),
            ("typed in the middle", lambda: write("two ", 130), "one two |three"),
            ("typed fast in the middle", lambda: write("and a half "), "one two and a half |three"),
            ("a part selected", lambda: keys(*["shift+Left"] * 11), "one two [and a half ]three"),
            ("typed over it", lambda: write("2 "), "one two 2 |three"),
            ("cut", lambda: keys("shift+Left", "shift+Left", "ctrl+x"), "one two |three"),
            ("pasted twice", lambda: keys("ctrl+v", "ctrl+v"), "one two 2 2 |three"),
            ("undone", lambda: keys("ctrl+z"), "one two 2 three"),
            ("a dead key", lambda: keys("Home", "dead_acute", "e"), "é|one two 2 three"),
        ]
        text = "éone two 2 three"
        if lines:
            steps += [
                ("a line started", lambda: (keys("End", lines), write("last")), f"{text}\nlast|"),
                ("typed on the first one", lambda: (keys("Up", "Home"), write("x ")),
                 f"x |{text}\nlast"),
            ]
            text = f"x {text}\nlast"
        for what, act, wanted in steps:
            act()
            read = ""
            for _ in range(2):
                deadline = time.time() + 4
                while time.time() < deadline:
                    read = shown(node)
                    if wanted in (read, read.replace("|", "")):
                        break
                    time.sleep(0.05)
                # A layout can come late, and write the field again.
                time.sleep(0.4)
                read = shown(node)
            if wanted not in (read, read.replace("|", "")):
                proof.shot(f"failed-{len(failures)}")
                failures.append(f"{name}, {what}: {read!r}, not {wanted!r}")
                print(f"FAILED: {failures[-1]}", flush=True)
                return
        if model:
            try:
                proof.expect(f"the model has the text of {name}", lambda r: r[model] == text, 5)
            except SystemExit as problem:
                failures.append(f"{name}: the model has another text")
                print(problem, flush=True)
                return
        print(f"OK: {name}", flush=True)

    def press(title):
        proof.reach(title, "push button")
        proof.key("space")
        time.sleep(1)

    time.sleep(1)
    proof.reach("Search sessions")
    field("the sidebar's search")
    proof.key("ctrl+a", "Delete")

    proof.key("ctrl+shift+n")
    proof.expect("the draft opens", lambda r: r["stage"] == "draft" and r["promptFocused"])
    field("a new session's prompt", lines="shift+Return", model="prompt")
    proof.reach("Session name")
    field("a new session's name")
    proof.key("Escape")
    proof.expect("the draft closes", lambda r: r["stage"] == "none")

    proof.ask("page conversation")
    time.sleep(3)
    press("Create My Theme")
    proof.reach("Describe the theme you want")
    field("a theme's description", lines="Return", model="themePrompt")
    proof.shot("theme")

    proof.ask("page templates")
    proof.expect("the templates' page", lambda r: r["settingsPage"] == "templates")
    time.sleep(1)
    press("New Template")
    proof.reach("Name")
    field("a template's name")
    proof.reach("Prompt")
    field("a template's prompt", lines="Return")
    proof.shot("template")

    proof.ask("page worktrees")
    proof.expect("the worktrees' page", lambda r: r["settingsPage"] == "worktrees")
    time.sleep(1)
    proof.reach("Path")
    field("the worktrees' path")

    proof.ask("page avatars")
    proof.expect("the avatars' page", lambda r: r["settingsPage"] == "avatars")
    time.sleep(1)
    press("Create a New Avatar, collapsed")
    proof.reach("Description")
    field("an avatar's description", lines="Return")

    if failures:
        sys.exit("FAILED: fields written over\n" + "\n".join(failures))
    print("OK: every field keeps its text, its caret and its selection", flush=True)
