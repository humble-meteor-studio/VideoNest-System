# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify the independently encoded frame IDs and carrier tones, without using the editor model."""
import array
import math
import subprocess
import sys


def decode(*args):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", *args, "-"])


def check_video(label, *args):
    raw = decode(*args, "-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo")
    assert len(raw) == 384*192*100, (label, len(raw))
    for i in range(100):
        frame = raw[i*384*192:(i+1)*384*192]

        def barcode(y, left, step):
            return sum((frame[y*384+left+step*j+step//2] > 128) << j for j in range(12))

        # 60 Hz with frames 2 and 3 of each group of four removed.
        n = i*12//5 if i < 35 else (84+(i-35)*18//5 if i < 45 else
                                      (120+(i-75)*12//5 if i >= 75 else -1))
        expected = 0 if n < 0 else n - max(0, n % 4 - 1) + 1
        assert barcode(12, 0, 32) == expected, (label, i, barcode(12, 0, 32), expected)
        if 10 <= i < 35 or 65 <= i < 90:
            overlay = 26+i-10 if i < 35 else 121+(i-65)*12//5
            assert barcode(96, 96, 16) == overlay, (label, i, barcode(96, 96, 16), overlay)
        if 45 <= i < 65:
            assert (max(frame[140*384:]) > 128) == (50 <= i < 60), (label, "title", i)
    print("PASS", label, "100 decoded frame IDs, 50 overlays, gap and text boundaries")


check_video("stills", "-framerate", "25", "-i", "image-%03d.png")
check_video("movie", "-i", "final.mov")
samples = array.array("f", decode("-i", "final.mov", "-vn", "-ac", "1", "-ar", "48000", "-f", "f32le"))
assert len(samples) == 192000, len(samples)
for i in range(100):
    section = samples[i*1920+120:(i+1)*1920-120]
    tones = set()
    if i < 35 or i >= 75:
        tones.add(330)
    if 35 <= i < 45:
        tones.add(495)
    if 10 <= i < 35:
        tones.add(550)
    if 65 <= i < 90:
        tones.add(880)
    for freq in (330, 495, 550, 880):
        w = 2*math.pi*freq/48000
        power = math.hypot(*(sum(x*fn(w*j) for j, x in enumerate(section))
                             for fn in (math.cos, math.sin))) / len(section)
        assert math.isfinite(power) and (power > 0.02) == (freq in tones), (i, freq, power, tones)
    if not tones:
        assert max(map(abs, section)) < 0.0001, i
print("PASS 192000 audio samples, two tones, rate change, silence and return")
