"""Writes a `sessions.json` of many sessions made from the one a Mac wrote, all closed and in
progress, for the proof of a session's creation (#497).

Usage: creation-sessions.py <count> < mac-sessions.json > sessions.json
"""

import json
import sys
import uuid

count = int(sys.argv[1])
document = json.load(sys.stdin.buffer)
template = document["sessions"][1]


def session(index):
    lifecycle = {**template.get("lifecycle", {}), "status": "closed"}
    lifecycle["closedAt"] = lifecycle["updatedAt"]
    made = {
        **template,
        "id": str(uuid.uuid4()).upper(),
        "name": f"Session {index + 1}",
        "rank": index,
        "taskStatus": "doing",
        "lifecycle": lifecycle,
    }
    made.pop("statusHistory", None)
    return made


document["sessions"] = [session(index) for index in range(count)]
# ASCII: Windows' console encoding has no say in it.
json.dump(document, sys.stdout, ensure_ascii=True)
