# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Report complete per-format samples without hiding failures in other routes."""
from collections import defaultdict
from math import ceil, isclose, isfinite
from pathlib import Path
from statistics import median
import sys

KEYS = ("switch", "skip.forward", "skip.back", "scrub.forward", "scrub.back")


def read(path, count):
    values = defaultdict(list)
    lines = path.read_text().splitlines()
    for line in lines:
        if line.startswith("MEASURE "):
            _, key, raw, target, pts = line.split()
            value = float(raw)
            if not (isfinite(value) and value >= 0 and isfinite(float(pts))):
                raise ValueError(line)
            values[key].append(value)
    if ("PASS" not in lines or any(line.startswith("FAIL") for line in lines)
            or any(len(values[k]) != count for k in KEYS)):
        raise ValueError(f"{path.name} incomplete {[len(values[k]) for k in KEYS]}")
    return values


def compare(folder, count, formats):
    failed = False
    if count != 100:
        print("SMOKE ONLY. Fewer than 100 samples.")
    print("sample format metric statistic count reference_ms candidate_ms delta")
    manifest = folder / "repeats.txt"
    repeats = int(manifest.read_text()) if manifest.exists() else 1
    if not 1 <= repeats <= 10:
        raise ValueError("Invalid repeat count")
    rounds = [folder / f"round-{i+1}" for i in range(repeats)] if repeats > 1 else [folder]
    for ext in formats:
        pairs = []
        for trial in rounds:
            try:
                a, b = [read(trial / f"{label}-{ext}.log", count) for label in ("reference", "candidate")]
                pairs.append((trial.name if trial != folder else "single", a, b))
            except (ValueError, OSError) as exc:
                print("INCOMPLETE", trial.name, ext, exc)
                failed = True
        if len(pairs) == len(rounds) and len(pairs) > 1:
            pooled = [{key: [v for pair in pairs for v in pair[col][key]] for key in KEYS} for col in (1, 2)]
            pairs.append(("pooled", *pooled))
        for comparison, a, b in pairs:
            for key in KEYS:
                stats = {"median": median, "p95": lambda xs: sorted(xs)[ceil(.95 * len(xs))-1]}
                for name, stat in stats.items():
                    ref = stat(a[key])
                    value = stat(b[key])
                    over = value > ref * 1.05 and not isclose(value, ref * 1.05, rel_tol=1e-12)
                    failed |= over and count == 100
                    status = "SMOKE" if count < 100 else ("REVIEW" if over else "OK")
                    delta = f"{100 * (value / ref - 1):+.2f}%" if ref > 0 else "n/a"
                    print(comparison, ext, key, name, len(a[key]), f"{ref:.3f}", f"{value:.3f}", delta, status)
    return int(failed)


if __name__ == "__main__":
    sys.exit(compare(Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]))
