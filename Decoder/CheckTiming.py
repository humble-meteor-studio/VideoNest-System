#!/usr/bin/env python3
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Optional development check of decoded A/V timing, without a display or speakers.

Pass a release or preview AVIDecoder and a local development FFmpeg executable with lavfi,
libmp3lame, libvpx, libvorbis and libopus. Neither executable is downloaded.
Synthetic media and raw output exist only for this check.
"""

import argparse
import array
import subprocess
import tempfile
from pathlib import Path


PROFILES = {
    "asf": [("wmv1", "wmav1"), ("wmv2", "wmav2"), ("wmv2", "pcm_s16le"),
            ("wmv2", "libmp3lame"), ("mjpeg", "wmav2")],
    "avi": [(video, audio) for video in ("msmpeg4", "mpeg4")
            for audio in ("libmp3lame", "pcm_s16le", "wmav2")],
    "webm": [("libvpx", "libvorbis"), ("libvpx", "libopus"), ("libvpx-vp9", "libvorbis")],
}


def profiles(helper):
    inventory = subprocess.check_output([helper, "--inventory"], timeout=10).splitlines()
    here = Path(__file__).parent
    if inventory == (here / "inventory.txt").read_bytes().splitlines():
        return PROFILES
    if inventory != (here / "release.txt").read_bytes().splitlines():
        raise ValueError("Unexpected decoder profile")
    return {"avi": [("mpeg4", "libmp3lame"), ("mpeg4", "pcm_s16le")],
            "webm": [("libvpx", "libopus"), ("libvpx", "libvorbis")]}


def generate(ffmpeg, path, video, audio, rate):
    # Four 200 ms flashes and tones start together at 1, 3, 5 and 7 seconds.
    pattern = "between(mod(t,2),1,1.2)"
    picture = f"color=black:s=96x64:r=25:d=9,drawbox=c=white:t=fill:enable='{pattern}'"
    sound = f"aevalsrc='if({pattern},0.7*sin(2*PI*702*t),0)':s={rate}:d=9"
    extra = ["-bf", "2"] if video == "mpeg4" else []
    subprocess.run([ffmpeg, "-v", "error", "-nostdin", "-f", "lavfi", "-i", picture,
                    "-f", "lavfi", "-i", sound, "-ac", "2", "-c:v", video, "-g", "13",
                    "-c:a", audio, "-b:a", "112k", *extra, path], check=True, timeout=30)


def verify(helper, path, container, tolerance):
    def decode(*args):
        with path.open("rb") as source:
            return subprocess.check_output([helper, *args, container], stdin=source, timeout=22)

    w, h, num, den, frames, rate, channels, duration = map(int, decode("--probe").split())
    if (w, h, num, den, frames, duration, channels) != (96, 64, 25, 1, 225, 9000, 2):
        raise ValueError(f"{path.name} has an unexpected timeline")
    offsets = []
    # Deliberately seek out of order. Cross a block boundary at every onset.
    for second in (1, 7, 3, 5):
        luma = []
        pcm = array.array("h")
        for start in (second * num - 8, second * num):
            raw = decode("--block", str(start), "8")
            end = 8 * 2 * w * h
            samples = (start + 8) * rate // num - start * rate // num
            if len(raw) != end + samples * channels * 2:
                raise ValueError(f"{path.name} has incorrect sample boundaries")
            luma.extend(raw[1:end:2*w*h])
            pcm.frombytes(raw[end:])
        flash = next((i for i, y in enumerate(luma) if y > 128), None)
        tone = next((i for i, value in enumerate(pcm[::channels]) if abs(value) > 4096), None)
        if flash != 8 or tone is None:
            raise ValueError(f"{path.name} failed at marker {second}")
        offsets.append((tone / rate - flash / num) * 1000)
    if max(map(abs, offsets)) > tolerance or max(offsets) - min(offsets) > 2:
        raise ValueError(f"{path.name} marker offsets in ms {offsets}")
    print(f"PASS {path.name} offset {min(offsets):+.3f} to {max(offsets):+.3f} ms")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper")
    parser.add_argument("ffmpeg")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="videonest-timing-") as directory:
        for ext, combinations in profiles(options.helper).items():
            for video, audio in combinations:
                for rate in (44100, 48000):
                    path = Path(directory) / f"{video}-{audio}-{rate}.{ext}"
                    generate(options.ffmpeg, path, video, audio, rate)
                    # AVI MP3 can retain encoder delay. Keep its original PCM
                    # rather than trimming audio without reliable skip metadata.
                    tolerance = 30 if ext == "avi" and audio == "libmp3lame" else 2
                    container = "matroska" if ext == "webm" else ext
                    verify(options.helper, path, container, tolerance)


if __name__ == "__main__":
    main()
