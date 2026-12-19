# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Generate and independently decode numbered synthetic Review fixtures."""
from pathlib import Path
import array
import subprocess
import sys

ff = sys.argv[1]
paths = ["A/Intervju.mov", "B/Sjö.mov", "C/Sjö.mov", "B/Brygga.mov"]
cuts = [(0, 50, 125), (1, 0, 50), (0, 250, 350), (2, 25, 75), (3, 0, 25)]
w, h = 320, 180

def run(*args):
    return subprocess.check_output([ff, '-nostdin', '-loglevel', 'error', '-n', *args])

def create():
    for directory in ["A", "B", "C", "Selection"]:
        Path(directory).mkdir()
    for i, name in enumerate(paths):
        duration = 15 if i == 0 else 4
        color = ["darkblue", "darkgreen", "maroon", "purple"][i]
        text = f"drawtext=fontfile=/System/Library/Fonts/Supplemental/Arial.ttf:text='ID{i}  %{{n}}':fontsize=48:fontcolor=white:x=20:y=55"
        run('-f', 'lavfi', '-i', f'color={color}:s={w}x{h}:r=25:d={duration}',
            '-f', 'lavfi', '-i', f'aevalsrc=if(lt(mod(n\\,1920)\\,4)\\,0.3\\,0):s=48000:d={duration}',
            '-vf', text, '-c:v', 'libx264', '-crf', '6', '-preset', 'veryfast', '-g', '25',
            '-threads', '2', '-ac', '2', '-c:a', 'pcm_s16le', name)
    for i in range(8):
        group = ('both_alt' if i < 4 else 'both_only' if i == 4 else 'alt' if i == 5 else 'other')
        Path(f'Selection/{i}-{group}.mov').write_bytes(Path(paths[1]).read_bytes())
    for name in ['NTSC', 'VFR']:
        rate = '30000/1001' if name == 'NTSC' else '50'
        options = [] if name == 'NTSC' else ['-vf', 'select=not(eq(mod(n\\,4)\\,2))', '-fps_mode', 'vfr']
        run('-f', 'lavfi', '-i', f'testsrc2=s=240x160:r={rate}:d=3', *options,
            '-c:v', 'libx264', '-threads', '2', '-g', '12', '-crf', '12', f'{name}.mov')

def decode(file):
    pixels = run('-i',file,'-map','0:v:0','-pix_fmt','gray','-fps_mode','passthrough','-f','rawvideo','-')
    n = w*h
    assert len(pixels) % n == 0
    table = bytes(int(x>155) for x in range(256))
    return [int(''.join(map(str,pixels[i+52*w:i+110*w].translate(table))), 2) for i in range(0, len(pixels), n)]

def verify():
    sources = [decode(path) for path in paths]
    output = decode("Delivery.mov")
    expected = [(src, f) for src, a, b in cuts for f in range(a, b)]
    assert len(expected) == len(output) == 300
    worst = 0
    for i, (src, frame) in enumerate(expected):
        actual = output[i]
        diff = bin(actual ^ sources[src][frame]).count('1')
        other = min(bin(actual ^ pic).count('1') for j, frames in enumerate(sources)
                    for k, pic in enumerate(frames) if (j,k) != (src,frame))
        assert diff < other, (i,src,frame,diff,other)
        worst = max(worst, diff)
        if i in (0, 74,75,124,125,224,225,274,275,299):
            print(f'Decoded {i} → ID{src} frame {frame} · mismatch {diff} pixels, nearest other {other}')
    samples = array.array('h',run('-i','Delivery.mov','-map','0:a:0','-f','s16le','-'))
    assert len(samples) == 2*576000, len(samples)
    for ch in range(2):
        clicks = [i for i,v in enumerate(samples[ch::2]) if abs(v)>4096]
        assert clicks == [n*1920+j for n in range(300) for j in range(4)], (ch, clicks[:8], clicks[-8:])
    print(f'PASS U13 all 300 unique frame IDs, worst glyph mismatch {worst} px, PCM 576000 frames per channel, all 300 clicks per channel at expected 48 kHz offsets')

if sys.argv[2] == 'create': create()
elif sys.argv[2] == 'verify': verify()
