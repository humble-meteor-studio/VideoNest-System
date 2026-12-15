"""Compare timings and sampled Y/UV values for identical requests from two builds."""
import statistics
import sys


def rows(path):
    with open(path) as source:
        if next(source).split() != ["sample", "kind", "index", "ms", "fingerprint"]:
            raise ValueError("Unexpected header")
        return [row.split() for row in source if row.strip()]


base = rows(sys.argv[1])
for path in sys.argv[1:]:
    current = rows(path)
    if len(base) != 532 or len(base) != len(current):
        raise ValueError("Incomplete run")
    if any(a[:3] != b[:3] or a[4] != b[4] for a, b in zip(base, current)):
        raise ValueError("Frame mismatch")
    for kind in ("open", "jump", "back", "forward", "stream"):
        times = [float(row[3]) for row in current if row[1] == kind]
        p95 = statistics.quantiles(times, n=20, method="inclusive")[18]
        metrics = statistics.mean(times), statistics.median(times), p95, max(times)
        print(kind, len(times), "mean/median/p95/max ms", *(round(x, 2) for x in metrics))
    print("matched", len(current))
