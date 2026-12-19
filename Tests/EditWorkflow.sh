#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-workflow.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir -p home tmp session Archive/{Trips,Extras}
# Index 2040 is the only green frame and 3839 the only blue one. Red
# immediately outside and yellow inside catch a one-frame shift either way.
generate() { "$ff" -nostdin -loglevel error -n "$@"; }
generate -f lavfi -i "color=red:s=192x128:r=10:d=2700,drawbox=c=yellow:t=fill:enable='between(n,2041,3838)',drawbox=c=lime:t=fill:enable='eq(n,2040)',drawbox=c=blue:t=fill:enable='eq(n,3839)'" \
    -f lavfi -i "sine=f=240:r=32000:d=204[a];sine=f=440:r=32000:d=90[b];sine=f=880:r=32000:d=90[c];sine=f=240:r=32000:d=2316[d];[a][b][c][d]concat=n=4:v=0:a=1" \
    -c:v libx264 -preset ultrafast -threads 2 -g 20 -sc_threshold 0 -c:a aac -b:a 48k Archive/Trips/Long.mp4
generate -f lavfi -i "color=red:s=192x128:r=10:d=4,drawbox=x=96:y=0:w=96:h=128:c=blue:t=fill" \
    -f lavfi -i sine=f=330:r=32000:d=4 -f lavfi -i sine=f=660:r=32000:d=4 \
    -map 0:v -map 1:a -map 2:a -c:v libx264 -g 10 -bf 0 -c:a aac Archive/Extras/First.mov
generate -f lavfi -i color=lime:s=192x128:r=10:d=2 -c:v libx264 -g 10 -bf 0 Archive/Extras/Second.mov
cp Archive/Extras/First.mov Archive/Extras/Untouched.mov
shasum -a 256 Archive/{Trips,Extras}/* > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/EditWorkflowChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check edit
shasum -a 256 Archive/Trips/Excerpt.mp4 > copy
./check restore
shasum -a 256 -c before
shasum -a 256 -c copy

# Decode outputs independently, including coded frames hidden by edit lists.
python3 - "$ff" <<'PY'
import array, subprocess, sys
def decode(name, options, raw=False):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error",
        *(["-ignore_editlist", "1"] if raw else []), "-i", name, *options, "-"])
def pixels(name, count):
    data = decode(name, ["-vf", "scale=8:8", "-fps_mode", "passthrough",
                         "-pix_fmt", "rgb24", "-f", "rawvideo"], raw=True)
    assert len(data) == 192 * count, (name, len(data) / 192, count)
    return data
def verify(data, index, expect, tolerance=40):
    # Sample both halves. Color conversion when rendering the crop can
    # reduce the green level, but must never introduce a red or blue scene.
    for column in (2, 4, 6):
        p = index * 192 + (32 + column) * 3
        color = tuple(data[p:p+3])
        assert len(color) == 3 and all(abs(x-y) <= tolerance for x,y in zip(color, expect)), (index, column, color, expect)
def audio(name):
    return array.array("h", decode(name, ["-af", "aresample=8000:async=1:first_pts=0",
                                          "-ac", "1", "-f", "s16le"]))
def tone(samples, t, hz):
    start = int(t * 8000)
    window = samples[start:start + 800]
    assert len(window) == 800
    measured = 10 * sum(x < 0 <= y for x,y in zip(window, window[1:]))
    assert abs(measured - hz) <= 20, (t, hz, measured)
green, blue, yellow = (0,255,0), (0,0,255), (255,255,0)
name = "Archive/Trips/Excerpt.mp4"
data = pixels(name, 1800)
for i in range(1800):
    verify(data, i, green if i == 0 else blue if i == 1799 else yellow)
sound = audio(name)
for t in [.015,89.87]: tone(sound, t, 440)
for t in [90.02,179.88]: tone(sound, t, 880)
print("PASS 1800 frames from [03:24,06:24), unique first and last markers, 440/880 Hz at both ends and transition")
# One second removed from the three-second trim, then two seconds appended.
mixed = pixels("Joined.mov", 40)
for i in range(40):
    verify(mixed, i, blue if i < 20 else green, tolerance=60)
tone(audio("Alternate.m4a"), .2, 660)
print("PASS cropped transformed picture at both sides of join and extracted second audio track")
PY
