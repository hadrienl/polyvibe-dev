"""Checks the two reports of the web view's proof (#506); exits 1 when a criterion is not met.

Usage: web-check.py, from the folder of report-first.json and report-second.json
"""

import json
import sys


def report(name):
    with open(name, encoding="utf-8") as file:
        return json.load(file)


def whole(layout, width):
    """The page is on screen, wide enough to be used, and not cut by the window."""
    return bool(
        layout
        and layout["pageOnScreen"]
        and (layout.get("pageWidth") or 0) >= width
        and layout.get("overflow") is not None
        and layout["overflow"] <= 1
    )


def takes_turns(run):
    web, session = run.get("narrowWeb") or {}, run.get("narrowSession") or {}
    return (
        whole(web, 350)
        and web["arrangement"] == "inTurn(showsWeb: true)"
        and session.get("arrangement") == "inTurn(showsWeb: false)"
        and not session["pageOnScreen"]
    )


def side_by_side(run):
    wide = run.get("wide") or {}
    return whole(wide, 200) and wide["arrangement"] == "beside" and not wide["choiceShown"]


first, second = report("report-first.json"), report("report-second.json")
checks = {
    "the first launch went to its end": first["done"] and not first["problems"],
    "the second launch went to its end": second["done"] and not second["problems"],
    "navigate, back, forward": first["addresses"][:4] == ["one", "two", "one", "two"],
    "several tabs, listed": first["tabs"] >= 2 and len(first["listedTabs"]) >= 2,
    "a picture of the page": first["pictureBytes"] > 1000,
    "no cookie at first": "proof=" not in (first.get("cookieBefore") or ""),
    "a cookie kept after a restart": "proof=kept" in (second.get("cookieBefore") or ""),
    "no cookie in the other project": first.get("otherProjectCookie") == ""
    and second.get("otherProjectCookie") == "",
    "the sign-in window opens and comes back": first["popupTabs"] == 1
    and "proof-code" in (first.get("signedIn") or "")
    and first["tabsAfterSignIn"] == first["tabs"],
    "the page is back once the panel is closed and opened": first["pageBack"]
    and second["pageBack"],
    "the window's button of the web view follows the panel, and an agent that opens it": all(
        [title.split(" Web View")[0] for title in run["button"]] == ["Show", "Hide", "Hide"]
        for run in (first, second)
    ),
    "narrow window: the session and the web view in turn, the page whole": takes_turns(first)
    and takes_turns(second),
    "narrow window: the choice between them is shown": all(
        (run.get(name) or {}).get("choiceShown")
        for run in (first, second)
        for name in ("narrowWeb", "narrowSession")
    ),
    "wide again: side by side, the page whole": side_by_side(first) and side_by_side(second),
    "microphone and camera asked": len(first["questions"]) == 2
    and all("127.0.0.1" in question for question in first["questions"]),
    "microphone and camera given": first["captures"]
    == ["capture given: audio", "capture given: video"],
}
for name, holds in checks.items():
    print(("OK: " if holds else "FAILED: ") + name)
sys.exit(0 if all(checks.values()) else 1)
