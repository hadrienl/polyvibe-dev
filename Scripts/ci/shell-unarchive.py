"""Brings the archived sessions of a copy of the Mac's session file back, closed (#493).

The interface proof's shortcuts go from one session to another, and the fixture a Mac wrote shows
one only, the other archived. This writes a derived file for that run alone, said to be one: the
archive taken off as the Mac's Unarchive takes it off, and the session put in the column of the
one shown — the sidebar shows one column of status at a time.

Usage: shell-unarchive.py <sessions.json>
"""

import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as file:
    document = json.load(file)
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
with open(path, "w", encoding="utf-8") as file:
    json.dump(document, file, ensure_ascii=False, indent=2)
