# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Instrument a disposable source copy, or analyse one complete trace."""
import sys
from pathlib import Path


def instrument():
    path = Path("Sources/VideoNest/HEVCView.swift")
    source = path.read_text()
    for before, after in [
        ("HEVCSurface(image: session.image,", "HEVCSurface(image: session.image, pts: session.pictureTime,"),
        ("    let image: CVPixelBuffer?", "    let image: CVPixelBuffer?\n    let pts: Double?"),
        ("        canvas.picture =", "        canvas.pts = pts\n        canvas.picture ="),
        ("        var picture: CIImage?", "        var pts: Double?\n        var picture: CIImage?"),
        ("            buffer.present(drawable)", """            if let pts {
                GraphicsTrace.track(pts, buffer, drawable, size)
            }
            buffer.present(drawable)""")
    ]:
        if source.count(before) != 1:
            raise ValueError(before)
        source = source.replace(before, after)
    path.write_text(source)
    path = Path("Sources/VideoNest/HEVCPlayback.swift")
    source = path.read_text()
    mark = "        image = picture.pixels"
    if source.count(mark) != 1:
        raise ValueError(mark)
    path.write_text(source.replace(mark, mark + '\n        print("IMAGE", picture.pts)'))


if __name__ == "__main__" and sys.argv[1:] == ["instrument"]:
    instrument()


def report(path):
    import math
    from statistics import median

    images, draws, gpu, shown = set(), {}, {}, {}
    origin = seconds = end = None
    with path.open() as trace:
        for line in trace:
            fields = line.split()
            if not fields:
                continue
            key = fields[0]
            if key == "FIXTURE":
                _, origin, seconds = map(int, fields[1:])
            if key == "IMAGE":
                images.add(int(fields[1]))
            if key == "DRAW":
                draws[int(fields[1])] = tuple(map(int, fields[2:]))
            if key == "GPU":
                gpu[int(fields[1])] = (fields[2] == "true", float(fields[3]), float(fields[4]))
            if key == "SHOWN":
                shown[int(fields[1])] = float(fields[2])
            if key == "DONE":
                end = float(fields[2])
            if key in ("SCREEN", "SWITCHES", "DONE", "FIXTURE", "FAIL"):
                print(line.rstrip())
    if not seconds or end is None or end < seconds + 3:
        raise ValueError("Incomplete run")

    # Count distinct source frames, not redraws. Warm up 2s and drain 1s.
    expected = {origin + (50 + i) * 40_000_000 for i in range(seconds * 25)}
    selected = {i: pts for i, (pts, _, _) in draws.items() if pts in expected}
    submitted = set(selected.values())
    failures, invalid, skipped, pending, times = 0, 0, 0, 0, []
    first = {}
    for i, pts in selected.items():
        status, start, stop = gpu.get(i, (False, 0, 0))
        if not status:
            failures += 1
        elif not 0 < start < stop < math.inf:
            invalid += 1
        else:
            times.append((stop - start) * 1000)
        if i not in shown:
            pending += 1
        elif shown[i] == 0:
            skipped += 1
        elif 0 < shown[i] < math.inf:
            first[pts] = min(first.get(pts, math.inf), shown[i])
        else:
            raise ValueError("Invalid presentedTime")
    ordered = [first[pts] for pts in sorted(first)]
    intervals = [(b - a) * 1000 for a, b in zip(ordered, ordered[1:])]
    print("SOURCE", len(expected), "images", len(expected & images), "submittedPTS", len(submitted),
          "presentedPTS", len(first), "draws", len(selected), "sizes", sorted({draws[i][1:] for i in selected}))
    print("CALLBACKS", "gpuFailedOrMissing", failures, "gpuInvalid", invalid, "presentationMissing", pending,
          "presentationZero", skipped)
    print("MISSING", "beforeImage", len(expected - images), "beforeSubmit", len(expected & images - submitted),
          "afterSubmit", len(submitted - first.keys()), "total", len(expected - first.keys()))
    if times:
        print("GPU_MS", "n", len(times), "sum", sum(times), "median", median(times),
              "p95", sorted(times)[math.ceil(.95 * len(times)) - 1], "max", max(times))
    if intervals:
        print("PRESENT_MS", "median", median(intervals), "max", max(intervals),
              "outOfOrder", sum(t <= 0 for t in intervals))
    if not times or not first or failures or invalid or pending:
        raise ValueError("Inconclusive GPU or presentation callbacks")
    if expected - first.keys() or submitted - images or any(t <= 0 for t in intervals):
        print("MISSING_PTS_NS", sorted(expected - first.keys()))
        raise ValueError("Missing or out-of-order frames")


if __name__ == "__main__" and sys.argv[1] == "report":
    report(Path(sys.argv[2]))
