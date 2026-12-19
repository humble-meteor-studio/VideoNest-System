# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Summarize paired PlayerBaseline trials. No pass for incomplete data."""
from pathlib import Path
from statistics import median
from math import ceil, isfinite, isclose
import sys
import collections

def read(folder, label):
    values = collections.defaultdict(list)
    for i in range(1, 6):
        for cache in ("cold", "warm"):
            lines = (folder/f"{label}-{i}-{cache}.log").read_text().splitlines()
            if "PASS" not in lines:
                raise ValueError(f"{label} {cache} {i} incomplete")
            for line in lines:
                if not line.startswith("MEASURE "):
                    continue
                _, key, raw = line.split()
                x = float(raw)
                if not isfinite(x) or x < 0:
                    raise ValueError(line)
                values[(cache, key)].append(x)
    for cache in ("cold", "warm"):
        for metric in ("controls.ms", "idle.rss_MiB", "idle.peak_MiB", "list.ms", "count.ms",
                       "folder.frame.ms", "playing.rss_MiB", "playing.peak_MiB"):
            if len(values[cache, metric]) != 5:
                raise ValueError((label, cache, metric))
    for metric in ("mov.switch.ms", "mp4.switch.ms", "mp4.skip.forward.ms", "mp4.skip.back.ms",
                   "mp4.scrub.forward.ms","mp4.scrub.back.ms"):
        if len(values["warm",metric]) != 100:
            raise ValueError((label,metric))
    return values

def main(folder, workload=""):
    ref = read(folder, "reference")
    comparison = any(folder.glob("candidate-*.log"))
    compare = read(folder, "candidate") if comparison else {}
    # Workloads exclusive to the new editor compare against an idle Player.
    # Only the candidate has an after-work sample in these two scenarios.
    extra = {("warm", "afterWork.rss_MiB"), ("warm", "afterWork.peak_MiB")}
    if comparison and workload in ("proxy", "queue"):
        for label, active in (("reference", False), ("candidate", True)):
            lines = (folder/f"{label}-5-warm.log").read_text().splitlines()
            counts = [int(line.split()[1]) for line in lines if line.startswith("LOAD ")]
            if (active and (len(counts) != 1 or counts[0] < 2)) or (not active and counts):
                raise ValueError(f"{label} unexpected background workload")
        for key in sorted(extra):
            if key in ref or len(compare.get(key, ())) != 1:
                raise ValueError(f"Unexpected workload metrics: {key}")
            print(*key, "candidate only", compare.pop(key)[0])
    if comparison and ref.keys() != compare.keys():
        raise ValueError("Mismatched metrics")
    exceeded = False
    print("profile metric statistic count reference candidate delta limit")
    for key in sorted(ref):
        a,b = ref[key],compare.get(key)
        limit = 10 if key[1].endswith("MiB") else 5
        if key[1].startswith("transport."):
            print(*key, "observed", len(a),a[0], b[0] if b else "-")
            continue
        stats = {"median": median}
        if len(a) >= 100:
            stats["p95"] = lambda v: sorted(v)[ceil(.95 * len(v))-1]
        for name,metric in stats.items():
            baseline = metric(a)
            if b is None:
                print(*key, name, len(a), f"{baseline:.3f}", "-", "-", f"{limit}%")
                continue
            value = metric(b)
            change = 100*(value/baseline - 1)
            over = change > limit and not isclose(change, limit, rel_tol=1e-12)
            exceeded |= over
            print(*key, name, len(a), f"{baseline:.3f}", f"{value:.3f}", f"{change:+.2f}%", f"{limit}%",
                  "REVIEW" if over else "OK")
    if comparison and exceeded:
        sys.exit("Investigate regressions and repeat under controlled load.")
    if not comparison:
        print("Reference only. No regression verdict.")
    library = "cloned archive fixtures" if (folder/"archive.sha256").exists() else "synthetic media"
    print(f"Scope: isolated PlayerView layout, 10k recursive {library}, MP4/MOV file switching and synthetic MP4 transport.")

if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else "")
