# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Synthetic archive and independent frame/PCM checks for Tests/SceneExport.sh."""
import array
import hashlib
import math
from pathlib import Path
import shutil
import subprocess
import sys

ff = [sys.argv[1], "-nostdin", "-loglevel", "error", "-n"]
archive = Path("archive")
order = [19] + list(range(19))


def digest():
    return "".join(str(path) + " " + hashlib.sha256(path.read_bytes()).hexdigest() + "\n"
                   for path in sorted(archive.rglob("*.mov")))


def create():
    # 20 distinct indexed movies among actual files in 20 nested folders.
    # Reuse a short two-frame movie for the 4980 non-selected files.
    subprocess.check_call(ff + ["-f", "lavfi", "-i", "color=s=128x64:r=25:d=0.08",
                                "-c:v", "libx264", "-threads", "1", "filler.mov"])
    for i in range(20):
        folder = archive / ("group%02d" % (i // 5)) / ("dir%02d" % i)
        folder.mkdir(parents=True)
        for j in range(250):
            target = str(folder / ("clip%03d.mov" % j))
            if j != 17 * i % 250:
                shutil.copyfile("filler.mov", target)
                continue
            src = "nullsrc=s=384x192:r=25:d=1,geq=lum='16+219*gt(bitand(N+%d,pow(2,floor(X/32))),0)':cb=128:cr=128"
            subprocess.check_call(ff + ["-f", "lavfi", "-i", src % (i * 32),
                "-f", "lavfi", "-i", "sine=f=%d:r=48000:d=1" % (400 + 50 * i),
                "-c:v", "libx264", "-threads", "2", "-g", "25", "-bf", "2", "-pix_fmt", "yuv420p",
                "-ac", "2", "-c:a", "pcm_s16le", target])
    Path("before.sha256").write_text(digest())


def decode(name, scenes):
    args = ff + ["-i", str(name)]
    raw = subprocess.check_output(args + ["-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo", "-"])
    audio = array.array("f", subprocess.check_output(args + ["-vn", "-ac", "1", "-f", "f32le", "-"]))
    assert len(raw) == 384*192*8*len(scenes), (name, len(raw))
    assert len(audio) == 15360*len(scenes), (name, len(audio))
    for k,i in enumerate(scenes):
        for j in range(8):
            base = (k*8+j)*384*192 + 48*384
            code = sum((raw[base+32*bit+16] > 128) << bit for bit in range(12))
            assert code == i*32 + i%10 + 2 + j, (name, i, j, code)
        samples = audio[k*15360:(k+1)*15360]
        w = (400+50*i)*2*math.pi/48000
        level = math.hypot(*(sum(x*fn(w*n) for n,x in enumerate(samples))
                             for fn in (math.cos, math.sin))) / len(samples)
        assert level > 0.02, (name, i, level)


if sys.argv[2] == "create":
    create()
else:
    decode("complete.mov", order)
    for k, i in enumerate(order):
        decode(Path("parts") / ("%03d - Cut %d.mov" % (k+1, i)), [i])
    retained = sorted(Path("alternate").glob("* - Cut *.mov"))
    assert 0 < len(retained) < 20
    for k, path in enumerate(retained):
        decode(path, [order[k]])
    assert digest() == Path("before.sha256").read_text()
    print("PASS all 5000 source hashes, film and 20 parts with 160 frame IDs and 307200 mono samples each in total")
    print("PASS decodable files retained after cancellation", len(retained))
