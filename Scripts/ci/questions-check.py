"""Checks one more language of the questions' proof (#849), for questions-windows.ps1 and
questions-linux.sh. Prints what it saw; ends with 1 when an answer is cut, or when the dialog that
is known to cut them is seen whole.

Usage: questions-check.py <place in questions.json> <windows|linux> < report.json
"""

import json
import pathlib
import sys

place, system = int(sys.argv[1]), sys.argv[2]
questions = pathlib.Path(__file__).with_name("questions.json")
question = json.loads(questions.read_text(encoding="utf-8"))[place]
reading = json.loads(sys.stdin.buffer.read())["readings"][place]
language = question["language"]
assert reading["language"] == language, reading
assert sorted(reading["shown"]) == sorted(question["answers"]), f"{language}: not all shown, {ascii(reading['shown'])}"
if question.get("isUnwrapped") and system == "windows":
    assert reading["cut"], f"{language}: WinUI's own dialog cuts nothing, the measure proves nothing"
    print(f"OK: {language}, WinUI's own dialog cuts {len(reading['cut'])} answer(s), and it is seen")
else:
    assert not reading["cut"], f"{language}: cut, {ascii(reading['cut'])}"
    print(f"OK: {language}, the three answers are whole")
