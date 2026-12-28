"""Writes a `sessions.json` of many sessions made from the one a Mac wrote, all closed and in
progress, for the proof of a session's creation (#497).

With a number of children, the first session is a coordinator and the next ones are its children
(#914).

Usage: creation-sessions.py <count> [<children>] < mac-sessions.json > sessions.json
"""

import json
import sys
import uuid

count = int(sys.argv[1])
children = int(sys.argv[2]) if len(sys.argv) > 2 else 0
coordinator = str(uuid.uuid4()).upper()
document = json.load(sys.stdin.buffer)
template = document["sessions"][1]


def session(index):
    lifecycle = {**template.get("lifecycle", {}), "status": "closed"}
    if children:
        # One minute apart, the first one last at work: listed in their order.
        lifecycle["updatedAt"] = f"2026-09-21T15:{59 - index}:00.000Z"
    lifecycle["closedAt"] = lifecycle["updatedAt"]
    made = {
        **template,
        "id": coordinator if index == 0 else str(uuid.uuid4()).upper(),
        "name": f"Session {index + 1}",
        "rank": index,
        "taskStatus": "doing",
        "lifecycle": lifecycle,
    }
    made.pop("statusHistory", None)
    if children and index == 0:
        made["coordination"] = {"role": "coordinator"}
    elif 0 < index <= children:
        made["coordination"] = {"role": "child", "coordinator": coordinator}
    return made


document["sessions"] = [session(index) for index in range(count)]
# ASCII: Windows' console encoding has no say in it.
json.dump(document, sys.stdout, ensure_ascii=True)
