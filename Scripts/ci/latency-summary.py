"""The time a key takes in the composer (#890), of the measures of latency_linux.py and
latency-windows.ps1: a table, and with a limit, a failure over it.

Usage: latency-summary.py [--limit <milliseconds>], the measures in the file LATENCY_MEASURES names.
"""

import json
import os
import sys


def rank(values, part):
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * part))] if values else float("nan")


def main():
    with open(os.environ["LATENCY_MEASURES"], encoding="utf-8-sig") as file:
        runs = json.load(file)
    limit = float(sys.argv[2]) if len(sys.argv) > 2 else None
    print("Milliseconds from the key to the letter on the screen. \"alone\": the window at rest;")
    print("\"in a row\": typed as soon as the one before is seen. \"cpu\": of the process, by key.")
    print(f"{'':44} {'alone':>7} {'worst':>7} {'in a row':>9} {'worst':>7} {'cpu':>7} {'lost':>5}")
    failed = False
    for run in runs:
        alone, row = run["alone"], run["row"]
        print(f"{run['name']:44} {rank(alone, .5):7.0f} {rank(alone, .95):7.0f}"
              f" {rank(row, .5):9.0f} {rank(row, .95):7.0f} {run['cpu']:7.0f} {run['lost']:5}")
        if run.get("control"):
            continue
        # The median, and two keys not seen allowed: one held up by the machine says nothing of the
        # application.
        if run["lost"] > 2 or limit is not None and not max(rank(alone, .5), rank(row, .5)) <= limit:
            failed = True
    if limit is not None and failed:
        sys.exit(f"FAILED: a key takes more than {limit:.0f} ms, or was not seen")


if __name__ == "__main__":
    main()
