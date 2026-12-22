"""Writes a `sessions.json` of many sessions made from the one a Mac wrote, all closed and in
progress, for the proof of a session's creation (#497).

Usage: creation-sessions.py <mac-sessions.json> <output sessions.json> <count>
"""

import json
import sys
import uuid

source, output, count = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(source, encoding="utf-8") as file:
    document = json.load(file)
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
with open(output, "w", encoding="utf-8") as file:
    json.dump(document, file)
