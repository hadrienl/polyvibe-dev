"""Checks the proof of the web view's tools (#507); exits 1 when a criterion is not met.

Run in the proof's folder, which has the report of the window and the folder of web-agent.py.

Usage: web-agent-check.py <address of the other site>
"""

import json
import os
import struct
import sys

folder, away = "agent", sys.argv[1]
with open("report-agent.json", encoding="utf-8") as file:
    window = json.load(file)
with open("agent/answers.json", encoding="utf-8") as file:
    agent = json.load(file)
steps = {step["step"]: step for step in agent["steps"]}
site = away.split("://")[1]


def said(step, *words):
    """The step went well and said these words."""
    found = steps.get(step) or {}
    return not found.get("isError", True) and all(word in found["text"] for word in words)


def refused(step, *words):
    found = steps.get(step) or {}
    return bool(found.get("isError")) and all(word in found["text"] for word in words)


def size(name):
    try:
        with open(os.path.join(folder, name), "rb") as file:
            head = file.read(24)
        return struct.unpack(">II", head[16:24]) if head[1:4] == b"PNG" else (0, 0)
    except OSError:
        return (0, 0)


def traced(*words):
    return any(all(word in line for word in words) for line in window["trace"])


def answer(step):
    try:
        return json.loads(steps[step]["text"])
    except (KeyError, ValueError):
        return None


TOOLS = [
    "tabs_list", "tab_open", "tab_navigate", "tab_reload", "tab_activate", "tab_close",
    "page_read", "page_screenshot", "page_console", "page_evaluate", "page_click", "page_fill",
]
questions = window["questions"]
hidden, shown, behind = size("hidden.png"), size("shown.png"), size("behind.png")
checks = {
    "the window went to its end": window["done"] and not window["problems"],
    "every tool offered, and called": sorted(agent["tools"]) == sorted(TOOLS)
    and {step.get("tool") for step in agent["steps"]} >= set(TOOLS),
    "another session stayed on screen, and the agent's was marked": window["stayedHidden"]
    and window["wasMarked"],
    "tab_open": said("open", '"loaded":true', '"title":"agent page"'),
    "page_read": said("read", "heading “Tasks” (level 1)", "button “Save”")
    and said("read text", "3 open"),
    "page_fill": said("fill", "New task") and said("fill secret"),
    "page_click": said("click", "Clicked button “Save”") and refused("stale", "stale"),
    "a dialog nobody sees does not hold the page": said("dialog", "Clicked")
    and steps["dialog"]["seconds"] < 10
    and answer("size") == [1280, "Kept"],
    "a link to a new window opens a tab": said("click link", "Clicked")
    and [tab["url"].rsplit("/", 1)[1] for tab in answer("windows") or []] == ["agent", "two"],
    f"page_screenshot of a page behind another ({behind[0]}×{behind[1]})": said("picture behind")
    and min(behind) >= 200,
    "page_evaluate": answer("evaluate") == "1"
    and answer("evaluate values") == [1, 0, True, None, "é"]
    and answer("evaluate body") == {"n": 2}
    and refused("evaluate error", "on purpose")
    and "Error:" not in steps["evaluate error"]["text"],
    "page_console": said("console", "log: ready", "error: saved Ship", "error: Uncaught Error: boom")
    and "log: ready" not in steps["console errors"]["text"],
    f"page_screenshot of a page in no window ({hidden[0]}×{hidden[1]})": hidden[0] >= 300
    and hidden[1] >= 300
    and max(hidden) <= 1568
    and os.path.getsize(os.path.join(folder, "hidden.png")) > 2000,
    f"page_screenshot of a page on screen ({shown[0]}×{shown[1]})": min(shown) >= 200
    and max(shown) <= 1568,
    "tabs_list": len(answer("list") or []) == 2,
    "tab_activate, tab_navigate, tab_reload, tab_close": said("activate", "is in front")
    and said("navigate", "one page")
    and said("reload", "one page")
    and said("close", "is closed"),
    "a file of this computer": said("open file", "File page") and said("read file", "Héllo"),
    "an address that is no page refused, a server not started said": refused("refused address")
    and "Nothing is listening" in steps["nobody listens"]["text"],
    "the vibe command": steps["vibe"]["status"] == 0 and "agent page" in steps["vibe"]["text"],
    "another site is asked: read, then act": len(questions) == 3
    and all(site.split(":")[0] in question["text"] for question in questions)
    and not questions[0]["offersAlways"]
    and questions[1]["offersAlways"]
    and questions[2]["offersAlways"],
    "nothing of it told before": '"title":""' in steps["open away"]["text"],
    "allowed, it is read for the session": said("read away", "3 open") and said("console away"),
    "refused, nothing is done": refused("click refused", "The user refused"),
    "always allowed, it acts without asking": said("fill allowed") and said("click allowed", "Save"),
    "the user sees each action": traced("page_fill", "← Ship")
    and traced("page_click", "Save", site)
    and traced("page_evaluate")
    and traced("page_screenshot")
    and traced("tab_open")
    and not traced("hunter2"),
    "the settings list the site": window["grants"] == [away]
    and away in window["settings"],
}
if "xdg-open" in steps:
    checks["xdg-open shows the page in the web view"] = (
        steps["xdg-open"]["status"] == 0 and traced("tab_open", "/one")
    )
if "powershell" in steps:
    checks["from PowerShell, the whole address is opened"] = steps["powershell"][
        "status"
    ] == 0 and traced("tab_open", "/two?a=1&echo.b=2")
for name, holds in checks.items():
    print(("OK: " if holds else "FAILED: ") + name)
if not all(checks.values()):
    print(json.dumps(agent, ensure_ascii=False, indent=1))
sys.exit(0 if all(checks.values()) else 1)
