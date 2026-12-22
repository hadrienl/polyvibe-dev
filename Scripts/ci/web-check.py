"""Checks the two reports of the web view's proof (#506); exits 1 when a criterion is not met.

Usage: web-check.py, from the folder of report-first.json and report-second.json
"""

import json
import sys


def report(name):
    with open(name, encoding="utf-8") as file:
        return json.load(file)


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
    "microphone and camera asked": len(first["questions"]) == 2
    and all("127.0.0.1" in question for question in first["questions"]),
    "microphone and camera given": first["captures"]
    == ["capture given: audio", "capture given: video"],
}
for name, holds in checks.items():
    print(("OK: " if holds else "FAILED: ") + name)
sys.exit(0 if all(checks.values()) else 1)
