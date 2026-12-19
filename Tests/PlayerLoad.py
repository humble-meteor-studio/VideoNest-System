# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare repeat runs of PlayerBaseline.sh (no load, VN_PLAYER_LOAD=index or export).

Use independent directories idle-1, index-1, export-1, ... in the supplied directory.
Each run does background work only during the interactive subtest.
"""
import sys
from math import ceil, isfinite
from pathlib import Path
from statistics import median
from PlayerBaseline import read


def samples(folder, label, mode, rounds):
    results = {}
    manifests = set()
    for i in range(1, rounds + 1):
        trial = folder / f"{mode}-{i}"
        manifests.add((trial / f"{label}-source.sha256").read_bytes())
        data = read(trial, label)
        lines = (trial / f"{label}-5-warm.log").read_text().splitlines()
        loads = [line.split() for line in lines if line.startswith("LOAD ")]
        if len(loads) != int(mode != "idle"):
            raise ValueError(f"{trial} incomplete or unexpected workload")
        if loads:
            _, passes, _, size, _, duration, _ = loads[0]
            if (int(passes) < 2 or (int(size) > 0) != (mode == "export")
                    or not isfinite(float(duration)) or float(duration) <= 0):
                raise ValueError(loads)
            print("work", label, trial.name, "passes", passes, "bytes", size, "seconds", duration)
        for (profile, metric), values in data.items():
            if profile == "warm" and (len(values) == 100 or metric.startswith(("transport.", "afterWork."))):
                results.setdefault(metric, []).extend(values)
    if len(manifests) != 1 or not next(iter(manifests)):
        raise ValueError("Source changed during trials")
    return results, manifests.pop()


def compare(folder, rounds):
    if rounds < 1:
        raise ValueError("Missing trials")
    sources = {}
    failed = False
    for mode in ("idle", "index", "export"):
        pair = {}
        for label in ("reference", "candidate"):
            pair[label], manifest = samples(folder, label, mode, rounds)
            if sources.setdefault(label, manifest) != manifest:
                raise ValueError("Different sources across workloads")
        ref, can = pair["reference"], pair["candidate"]
        if ref.keys() != can.keys():
            raise ValueError("Unpaired data")
        for metric in sorted(ref):
            limit = 10 if metric.endswith("MiB") else 5
            n = len(ref[metric])
            if n != len(can[metric]) or n != rounds * (1 if limit == 10 else 100):
                raise ValueError(metric)
            stats = {"median": median}
            if limit == 5:
                stats["p95"] = lambda a: sorted(a)[ceil(0.95 * len(a)) - 1]
            for name, stat in stats.items():
                a, b = stat(ref[metric]), stat(can[metric])
                if min(a, b) <= 0:
                    raise ValueError(metric)
                delta = (b / a - 1) * 100
                over = delta > limit + 1e-10
                failed |= over
                print(mode, metric, name, n, f"{a:.3f}", f"{b:.3f}", f"{delta:+.2f}%",
                      f"{limit}%", "REVIEW" if over else "OK")
    return failed


if __name__ == "__main__":
    sys.exit(int(compare(Path(sys.argv[1]), int(sys.argv[2]))))
