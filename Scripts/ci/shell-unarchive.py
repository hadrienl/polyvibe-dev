"""Brings the archived sessions of a copy of the Mac's session file back, closed (#493).

The interface proof's shortcuts go from one session to another, and the fixture a Mac wrote shows
one only, the other archived. This writes a derived file for that run alone, said to be one: the
archive taken off as the Mac's Unarchive takes it off, and the session put in the column of the
one shown — the sidebar shows one column of status at a time.

Usage: shell-unarchive.py < sessions.json > derived.json
The file goes through the standard input and output, as bytes in UTF-8: no path is taken.
"""

import json
import sys

document = json.load(sys.stdin.buffer)
shown = [s["taskStatus"] for s in document["sessions"] if s.get("taskStatus") != "archived"]
column = shown[0] if shown else "done"
for session in document["sessions"]:
    if session.get("taskStatus") != "archived":
        continue
    session["taskStatus"] = column
    lifecycle = session["lifecycle"]
    lifecycle["status"] = "closed"
    lifecycle.pop("archivedAt", None)
    history = session.get("statusHistory", [])
    if history and history[-1].get("to") == "archived":
        history.pop()
sys.stdout.buffer.write(json.dumps(document, ensure_ascii=False, indent=2).encode("utf-8"))
