#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

# ffmpeg is only a fixture generator and independent output reader for tests.
generate() { "$ff" -nostdin -loglevel error -n "$@"; }
generate -f lavfi -i "color=red:s=320x192:r=25:d=4,drawbox=x=160:y=0:w=160:h=192:c=blue:t=fill" \
    -f lavfi -i sine=f=440:r=48000:d=4 -f lavfi -i sine=f=880:r=48000:d=4 \
    -map 0:v -map 1:a -map 2:a -c:v libx264 -g 25 -bf 0 -c:a aac primary.mp4
generate -f lavfi -i color=lime:s=192x320:r=30:d=3 -c:v libx264 -g 30 silent.mov
generate -display_rotation 90 -i primary.mp4 -map 0:v -map 0:a:0 -c copy portrait.mov
generate -f lavfi -i "testsrc2=s=320x192:r=30:d=5,select='lt(t,2)+not(mod(n,2))'" \
    -fps_mode vfr -c:v libx264 variable.mp4
generate -f lavfi -i "color=c=red:s=160x96:r=10:d=2700,drawbox=c=lime:t=fill:enable='gte(t,204)*lt(t,384)'" \
    -f lavfi -i sine=f=440:r=48000:d=2700 -c:v libx264 -preset ultrafast -g 20 -c:a aac -b:a 32k long.mp4
generate -f lavfi -i testsrc2=s=1600x900:r=30:d=2 -f lavfi -i sine=f=660:r=44100:d=2 \
    -c:v libx264 -preset ultrafast -g 30 -c:a aac large.mp4
generate -i primary.mp4 -map 0:v -map 0:a:0 -c copy original.mkv
shasum -a 256 primary.mp4 silent.mov portrait.mov variable.mp4 long.mp4 large.mp4 original.mkv > before
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "$root"/Sources/VideoNest/{CacheStamp,ClipExport*,Camera/ExportDestination}.swift "$root"/Tests/ClipExportChecks.swift -o check
./check
shasum -a 256 -c before

python3 - "$ff" <<'PY'
import array, subprocess, sys
def decode(name, *args, raw=False):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error",
        *(["-ignore_editlist", "1"] if raw else []), "-i", "copies/" + name, *args, "-"])
def pixels(name, count=None):
    data = decode(name, "-vf", "scale=8:8", "-fps_mode", "passthrough", "-pix_fmt", "rgb24",
                  "-f", "rawvideo", raw=count is not None)
    if count is not None:
        assert len(data) == count * 192, (name, "unexpected hidden frames", len(data) // 192)
    return data
def color(data, frame, column, channel):
    i = (frame * 64 + 4 * 8 + column) * 3
    rgb = data[i:i+3]
    assert len(rgb) == 3 and rgb[channel] > 170 and sum(rgb) - rgb[channel] < 80, (frame, column, tuple(rgb))

pixels("trim.mp4", 33)
pixels("cut.mp4", 58)
pixels("sync.mp4", 50)
pixels("balanced.mov", 60)
pixels("compact.mp4", 60)
pixels("portrait-limit.mp4", 60)
pixels("limited.mp4", 60)
for name, count, left, right in [("three.mp4", 1800, 1, 1), ("cropped.mp4", 100, 2, 2),
                                  ("portrait.mov", 25, 2, 0)]:
    data = pixels(name, count)
    for frame in [0, count - 1]:
        color(data, frame, 1, left)
        color(data, frame, 6, right)
mixed = pixels("mixed.mov")
# 30 silent frames, 33 frames with tone, 30 silent frames.
for frame, channel in [(0,1), (29,1), (30,0), (62,0), (63,1), (92,1)]:
    color(mixed, frame, 1, channel)
print("PASS raw frame counts, first and last colors, joins, crop, transform and orientation")

def audio(name):
    return array.array("h", decode(name, "-af", "aresample=8000:async=1:first_pts=0", "-ac", "1", "-f", "s16le"))
def tone(samples, t, hz):
    start = int(8000 * t)
    window = samples[start:start + 800]
    assert len(window) == 800
    count = sum(x < 0 <= y for x,y in zip(window, window[1:]))
    assert abs(count * 10 - hz) <= 20, (t, count, hz)
for name in ["alternate.mp4", "sound.m4a"]:
    tone(audio(name), .25, 880)
for name in ["balanced.mov", "compact.mp4", "portrait-limit.mp4", "limited.mp4"]:
    tone(audio(name), .25, 660)
long = audio("three.mp4")
tone(long, .05, 440)
tone(long, 179.85, 440)
for name in ["mixed.mov", "balanced-mix.mov"]:
    mixed = audio(name)
    active = [i / 8000 for i, x in enumerate(mixed) if abs(x) > 500]
    assert abs(active[0] - 1) < .035 and abs(active[-1] - 2.32) < .035, (active[0], active[-1])
    tone(mixed, 1.5, 440)
print("PASS alternate audio, extracted sound, three-minute tone and mixed audio joins")
PY
