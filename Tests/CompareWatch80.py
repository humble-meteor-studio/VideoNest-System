# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare serial Watch measurements. A warning calls for a targeted rerun."""
from pathlib import Path
from statistics import median
import sys


def load(path):
    lines = path.read_text().splitlines()
    route, = [line for line in lines if line.startswith("route ")]
    rows = [line.split() for line in lines if line.startswith(tuple("123456789-"))]
    if not rows or any(len(row) != 13 for row in rows):
        raise SystemExit("Missing or incomplete Watch sample")
    return route, rows


def compare(root):
    route, ref = load(root / "ref/log")
    current_route, current = load(root / "current/log")
    if route != current_route or [r[:2] for r in ref] != [r[:2] for r in current]:
        raise SystemExit("Cannot compare different audio routes or clip sequences")
    print(route)
    problems = []
    for direction, sign in [("Next", 1), ("Previous", -1)]:
        pairs = [[row for row in rows if int(row[0]) * sign > 0] for rows in [ref, current]]
        if len(pairs[0]) < 3:
            raise SystemExit("Use at least four videos with sound")
        print(direction, len(pairs[0]), "steps. Median / maximum ms from command, reference then candidate")
        for field, column in [("returned", 2), ("first frame", 7), ("second frame", 9)]:
            timings = [[int(row[column]) for row in series] for series in pairs]
            before, after = [median(series) for series in timings]
            print(field, before, max(timings[0]), "->", after, max(timings[1]))
            if after > before + max(10, before * .15) or max(timings[1]) > max(timings[0]) * 1.5 + 40:
                problems.append(direction + " " + field)
        covers = [int(row[11]) for row in pairs[1] if int(row[11]) >= 0]
        warm = [int(row[11]) for row in pairs[1] if int(row[12]) and int(row[11]) >= 0]
        print("cover", len(covers), "prepared", len(warm), "prepared median ms", median(warm) if warm else "-")
        if any(abs(float(row[10])) > .001 for row in pairs[1]):
            print("Check first frame timestamps against the file start")
    if problems:
        raise SystemExit("Check possible regression: " + ", ".join(problems))


if __name__ == "__main__":
    compare(Path(sys.argv[1]))
