"""Reads the terminal of a running Polyvibe over AT-SPI, as Orca reads it (#744): its text, the line
of its caret, and the text inserted while it runs. Not Orca itself, which a runner cannot listen
to; the requests and the events are the ones Orca uses.

Usage: python3 atspi-terminal.py <process id> <seconds to listen> <marker to wait for>

Prints JSON: whether the terminal was found, its role and name, its character count, its last
lines, the caret's offset and line, and the insertions told while listening. Stops listening once
an insertion holds the marker.
"""

import json
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib  # noqa: E402


def find_application(pid):
    desktop = Atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        application = desktop.get_child_at_index(index)
        if application is not None and application.get_process_id() == pid:
            return application
    return None


def find_terminal(root):
    stack = [root]
    seen = 0
    while stack and seen < 50_000:
        node = stack.pop()
        seen += 1
        if node.get_role() == Atspi.Role.TERMINAL:
            return node
        for index in range(node.get_child_count()):
            child = node.get_child_at_index(index)
            if child is not None:
                stack.append(child)
    return None


def read(terminal):
    text = terminal.get_text_iface()
    if text is None:
        return {"textInterface": False}
    # PyGObject gives the interface as the same Accessible, whose own get_text shadows the
    # Text interface's: its methods are called through Atspi.Text.
    count = Atspi.Text.get_character_count(text)
    contents = Atspi.Text.get_text(text, 0, count)
    caret = Atspi.Text.get_caret_offset(text)
    line = Atspi.Text.get_string_at_offset(text, caret, Atspi.TextGranularity.LINE)
    lines = contents.split("\n")
    return {
        "textInterface": True,
        "characterCount": count,
        "lastLines": [l for l in lines if l.strip()][-8:],
        "caretOffset": caret,
        "caretLine": line.content,
        "caretLineStart": line.start_offset,
        "caretLineEnd": line.end_offset,
    }


def main():
    pid = int(sys.argv[1])
    listen = float(sys.argv[2])
    marker = sys.argv[3]
    result = {"applicationFound": False, "terminalFound": False, "insertions": []}

    deadline = time.monotonic() + 30
    application = None
    while application is None and time.monotonic() < deadline:
        application = find_application(pid)
        if application is None:
            time.sleep(0.5)
    if application is None:
        print(json.dumps(result, indent=2))
        return
    result["applicationFound"] = True

    terminal = None
    while terminal is None and time.monotonic() < deadline:
        terminal = find_terminal(application)
        if terminal is None:
            time.sleep(0.5)
    if terminal is None:
        print(json.dumps(result, indent=2))
        return
    result["terminalFound"] = True
    result["role"] = terminal.get_role_name()
    result["name"] = terminal.get_name()

    insertions = result["insertions"]
    caret_moves = []
    loop = GLib.MainLoop()

    def on_insert(event):
        if event.source is None or event.source.get_role() != Atspi.Role.TERMINAL:
            return
        inserted = event.any_data if isinstance(event.any_data, str) else ""
        insertions.append({"offset": event.detail1, "length": event.detail2, "text": inserted})
        if marker in inserted:
            GLib.timeout_add(500, loop.quit)

    def on_caret(event):
        if event.source is not None and event.source.get_role() == Atspi.Role.TERMINAL:
            caret_moves.append(event.detail1)

    insert_listener = Atspi.EventListener.new(on_insert)
    insert_listener.register("object:text-changed:insert")
    caret_listener = Atspi.EventListener.new(on_caret)
    caret_listener.register("object:text-caret-moved")
    GLib.timeout_add(int(listen * 1000), loop.quit)
    loop.run()
    insert_listener.deregister("object:text-changed:insert")
    caret_listener.deregister("object:text-caret-moved")

    result["caretMoves"] = len(caret_moves)
    result["markerInserted"] = any(marker in i["text"] for i in insertions)
    # The text read after the output, as Orca reads it when asked for the current line.
    result.update(read(terminal))
    # Only the last insertions: a prompt's redraw is many small ones.
    result["insertionCount"] = len(insertions)
    result["insertions"] = insertions[-10:]
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
