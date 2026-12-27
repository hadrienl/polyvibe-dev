"""The conversation the composer is typed under (#890): a transcript of Claude Code's shape, which the
mock agent reads as its own, and lines added to it while one types, as an agent at work adds them.

Usage: latency_conversation.py write <exchanges>
       latency_conversation.py follow <seconds between two answers>
The transcript is the file LATENCY_TRANSCRIPT names.
"""

import json
import os
import sys
import time

ANSWER = """Looked at `Sources/App/Model.swift`: the update is made twice.

1. The **first** one comes from the window.
2. The second one from the [timer](https://example.com/timer).

```swift
func update() {
  guard needsUpdate else { return }
  needsUpdate = false
}
```

The tests pass."""


def line(kind, number, text):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    content = text if kind == "user" else [{"type": "text", "text": text}]
    return json.dumps({
        "type": kind, "uuid": f"{kind[0]}-{number}", "timestamp": stamp,
        "message": {"role": kind, "content": content}}) + "\n"


def main():
    command, amount, path = sys.argv[1], float(sys.argv[2]), os.environ["LATENCY_TRANSCRIPT"]
    if command == "write":
        with open(path, "w", encoding="utf-8", newline="\n") as file:
            for number in range(int(amount)):
                file.write(line("user", number, f"Request {number}: update the model once."))
                file.write(line("assistant", number, ANSWER))
        return
    number = 1_000_000
    while True:
        number += 1
        with open(path, "a", encoding="utf-8", newline="\n") as file:
            file.write(line("assistant", number, f"Step {number}. {ANSWER}"))
        time.sleep(amount)


if __name__ == "__main__":
    main()
