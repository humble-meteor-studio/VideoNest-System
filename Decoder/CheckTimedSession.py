#!/usr/bin/env python3
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare persistent ASF and Matroska reads with continuous decoding on the active profile."""

import argparse
import random
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
from CheckSession import framed, session
from CheckTiming import profiles


def check(helper, path, container, size):
    def cold(*args):
        with path.open("rb") as media:
            return subprocess.check_output([helper, *args, container], stdin=media, timeout=22)

    probe = cold("--probe")
    w, h, num, den, frames, rate, channels, duration = map(int, probe.split())
    if f"{w}x{h}" != size or channels != 2 or not 8950 <= duration <= 9050:
        raise ValueError(f"{path.name} unexpected timeline")
    stride = 2 * w * h

    def pcm(frame):
        return frames * stride + (frame * den * rate // num) * 2 * channels

    # Start at byte zero. No seek, index lookup or prediction in the reference.
    raw = cold("--block", "0", str(frames))
    if len(raw) != pcm(frames):
        raise ValueError(f"{path.name} incomplete reference")
    reads = 0
    with session(helper, path, probe, container=container) as (child, commands):
        def compare(kind, start, count=8):
            nonlocal reads
            end = min(start + count, frames)
            commands.write(f"{kind} {start} {end - start}\n".encode())
            expected = raw[start * stride:end * stride] if kind != "A" else b""
            if kind != "V":
                expected += raw[pcm(start):pcm(end)]
            if framed(child, commands, len(expected)) != expected:
                raise ValueError(f"{path.name} {kind} differs at frame {start}")
            reads += 1

        starts = list(range(0, frames, 8))
        for start in starts:
            compare("A", start)
            compare("V", start)
        commands.write(b"V 0 120\n")
        framed(child, commands, 120 * stride, cancel=True)
        random.Random(42).shuffle(starts)
        for start in [0, 210, 56, 12, 0] + starts + [0, 1, frames - 1]:
            commands.write(f"W {start}\nP {start}\n".encode())
            if start in (210, 56, 12):
                time.sleep(0.05)
            compare("A", start)
            compare("V", start)
        # Rewind across the first audio packet after combined and split reads.
        for start in (0, 127, 0):
            compare("S", start)
    print(f"PASS {path.name} {reads} exact reads and cancellation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper")
    parser.add_argument("ffmpeg")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="videonest-session-") as directory:
        combinations = profiles(options.helper)
        for ext in ("asf", "mkv", "webm"):
            for video, audio in combinations.get("asf" if ext == "asf" else "webm", []):
                for rate in (48000, 44100):
                    path = Path(directory) / f"{video}-{audio}-{rate}.{ext}"
                    fps = "25" if rate == 48000 else "30000/1001"
                    # Exercise both frame-threaded and small single-threaded sessions.
                    threaded = ext == "webm" and rate == 48000
                    size = "640x360" if threaded else "160x96"
                    extra = ["-deadline", "realtime", "-cpu-used", "6"] if threaded else []
                    subprocess.run([options.ffmpeg, "-v", "error", "-nostdin",
                                    "-f", "lavfi", "-i", f"testsrc2=s={size}:r={fps}:d=9",
                                    "-f", "lavfi", "-i", f"sine=f=507:sample_rate={rate}:d=9",
                                    "-ac", "2", "-c:v", video, "-g", "60", "-c:a", audio,
                                    "-b:a", "112k", *extra, path], check=True, timeout=30)
                    check(options.helper, path, "asf" if ext == "asf" else "matroska", size)


if __name__ == "__main__":
    main()
