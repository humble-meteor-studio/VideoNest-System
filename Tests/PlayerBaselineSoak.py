# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare two complete PlayerBaselineSoak.sh output directories."""
import math
import statistics
import sys
from pathlib import Path


def fields(tokens):
    if len(tokens) % 2:
        raise ValueError(f"Unpaired fields: {tokens}")
    return dict(zip(tokens[::2], tokens[1::2]))


def read(folder):
    samples = {}
    summary = {}
    leads = []
    lines = (folder / "run.log").read_text().splitlines()
    if "PASS" not in lines or any(line.startswith("FAIL") for line in lines):
        raise ValueError(f"Unfinished or failed run in {folder.name}")
    for line in lines:
        row = line.split()
        if not row:
            continue
        if row[0] == "SAMPLE":
            if row[1] in samples:
                raise ValueError("Duplicate sample")
            sample = fields(row[2:])
            for key in ("rss_MiB", "peak_MiB", "cpu_sec", "time", "temp_bytes"):
                value = float(sample[key])
                if not math.isfinite(value) or value < 0:
                    raise ValueError(line)
                sample[key] = value
            samples[row[1]] = sample
        elif row[0] in ("SWITCHES", "PLAY", "EDITORS_AFTER_PLAYBACK"):
            summary.update(fields(row))
        elif row[0] == "AUDIO":
            summary.update(fields(row[1:]))
        elif row[0] == "TAP":
            tap = fields(row)
            # Compare actual timestamp coverage, including the changing amount
            # decoded ahead of playback. Do not convert this to speaker delay.
            lead = float(tap["audioEnd"]) - float(tap["TAP"])
            if not math.isfinite(lead) or lead < -0.1:
                raise ValueError(f"Missing audio coverage: {line}")
            leads.append(lead)
    if int(summary["SWITCHES"]) != 100 or not 3600 <= float(summary["PLAY"]) < 3605:
        raise ValueError("Need a 100-switch, one-hour run")
    if int(summary["EDITORS_AFTER_PLAYBACK"]) or summary["audioEnabled"] != "true":
        raise ValueError("Retained editors or missing audio")
    if any(int(summary[k]) for k in ("gapSamples48k", "errors", "sourceStatus")):
        raise ValueError("Audio interruption")
    if len(leads) < 3599 or not -0.1 <= float(summary["minimumLead"]) <= min(leads):
        raise ValueError("Incomplete audio clock observations")
    if not 0 <= float(summary["maxFrameErrorSec"]) <= 0.1:
        raise ValueError("PCM frame count disagrees with audio timestamps")
    if int(summary["frames"]) < 1 or int(summary["decodedFrames"]) < 1:
        raise ValueError("Missing video or audio")
    start, end = samples["start"], samples["end"]
    elapsed = end["time"] - start["time"]
    if not math.isclose(elapsed, float(summary["PLAY"]), abs_tol=1):
        raise ValueError("Clock mismatch")
    playback = [sample for key, sample in samples.items() if key.startswith("play-")]
    times = [start["time"]] + [p["time"] for p in playback] + [end["time"]]
    if any(not 0 < b - a <= 35 for a, b in zip(times, times[1:])):
        raise ValueError("Missing 30-second samples")
    metrics = {k + ".rss_MiB": samples[k]["rss_MiB"]
               for k in ("idle", "player", "switch-100", "settled", "end")}
    metrics["last10min.rss_MiB"] = statistics.median(
        p["rss_MiB"] for p in playback if p["time"] >= end["time"] - 600)
    metrics["peak_MiB"] = max(p["peak_MiB"] for p in samples.values())
    metrics["cpu_sec"] = end["cpu_sec"] - start["cpu_sec"]
    metrics["max_temp_bytes"] = max(p["temp_bytes"] for p in samples.values())
    for k in ("media_sec", "stalls", "frames", "outputGaps", "decodedFrames", "gapSamples48k"):
        metrics[k] = int(summary[k]) if k != "media_sec" else float(summary[k])
    metrics["minimumLead_sec"] = float(summary["minimumLead"])
    metrics["firstMinute.medianLead_sec"] = statistics.median(leads[:60])
    metrics["lastMinute.medianLead_sec"] = statistics.median(leads[-60:])
    metrics["maxFrameError_sec"] = float(summary["maxFrameErrorSec"])
    metrics["callbacks"] = int(summary["callbacks"])
    return metrics, summary["accessLogDrops"], end["gpu_raw"]


def compare(a, b):
    if (a / "media.sha256").read_bytes() != (b / "media.sha256").read_bytes():
        raise ValueError("Mismatched playback fixtures")
    ref, drops_a, gpu_a = read(a)
    candidate, drops_b, gpu_b = read(b)
    print("metric reference candidate change limit status")
    pending = False
    for key, x in ref.items():
        y = candidate[key]
        if key.endswith("MiB"):
            if x <= 0 or y <= 0:
                raise ValueError("Invalid memory sample")
            over = y > x * 1.10
            pending |= over
            print(key, x, y, f"{100 * (y/x-1):+.2f}%", "10%", "REVIEW" if over else "OK")
        else:
            print(key, x, y, "-", "-", "OBSERVED")
    print("accessLogDrops", drops_a, drops_b, "- -", "UNMEASURED" if "n/a" in (drops_a, drops_b) else "OBSERVED")
    print("gpu_raw", gpu_a, gpu_b, "- -", "INCONCLUSIVE" if {"0", "n/a"} & {gpu_a, gpu_b} else "OBSERVED")
    print("Sampled output gaps are not physical display drops. No overall release verdict.")
    return int(pending or candidate["stalls"] > 0 or candidate["outputGaps"] > 0)


if __name__ == "__main__":
    sys.exit(compare(Path(sys.argv[1]), Path(sys.argv[2])))
