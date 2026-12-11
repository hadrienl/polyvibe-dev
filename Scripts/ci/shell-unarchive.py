"""Brings the archived sessions of a copy of the Mac's session file back, closed and done (#493).

The interface proof's shortcuts go from one session to another, and the fixture a Mac wrote shows
one only, the other archived. This writes a derived file for that run alone, said to be one: the
archive taken off as the Mac's Unarchive takes it off, nothing else changed.

Usage: shell-unarchive.py <sessions.json>
"""

import json
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as file:
    document = json.load(file)
for session in document["sessions"]:
    if session.get("taskStatus") != "archived":
        continue
    session["taskStatus"] = "done"
    lifecycle = session["lifecycle"]
    lifecycle["status"] = "closed"
    lifecycle.pop("archivedAt", None)
    history = session.get("statusHistory", [])
    if history and history[-1].get("to") == "archived":
        history.pop()
with open(path, "w", encoding="utf-8") as file:
    json.dump(document, file, ensure_ascii=False, indent=2)
