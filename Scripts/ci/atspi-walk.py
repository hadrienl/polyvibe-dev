"""Walks the accessible tree of a running application over AT-SPI, as Orca does when a window
gains focus, and prints what it found as JSON (#491). Not Orca itself, which a runner cannot
listen to; the requests are the same.

Usage: python3 atspi-walk.py <process id> <output.json>
"""

import json
import sys

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

LIMIT = 50_000


def find_application(pid):
    desktop = Atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        application = desktop.get_child_at_index(index)
        if application is not None and application.get_process_id() == pid:
            return application
    return None


def walk(root):
    count = 0
    roles = {}
    names = []
    stack = [root]
    while stack and count < LIMIT:
        node = stack.pop()
        count += 1
        role = node.get_role_name()
        roles[role] = roles.get(role, 0) + 1
        name = node.get_name()
        if name and len(names) < 25:
            names.append(f"{role} '{name}'")
        for index in range(node.get_child_count()):
            child = node.get_child_at_index(index)
            if child is not None:
                stack.append(child)
    return count, roles, names


def main():
    pid, output = int(sys.argv[1]), sys.argv[2]
    result = {"applicationFound": False}
    application = find_application(pid)
    if application is not None:
        result["applicationFound"] = True
        try:
            count, roles, names = walk(application)
            result.update(elements=count, roles=roles, firstNamed=names)
        except Exception as error:  # noqa: BLE001 - the error is the finding
            result["walkError"] = str(error)
    with open(output, "w", encoding="utf-8") as file:
        json.dump(result, file, indent=2)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
