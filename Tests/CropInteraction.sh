#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-crop.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=red:s=320x180:r=25:d=2,drawbox=x=160:y=0:w=160:h=180:c=blue:t=fill" \
    -an -c:v libx264 -g 25 -bf 0 -threads 2 source.mp4
"$ff" -nostdin -loglevel error -n -display_rotation 90 -i source.mp4 -c copy portrait.mov
shasum -a 256 source.mp4 portrait.mov > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/CropInteractionChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check
shasum -a 256 -c before
python3 - "$ff" <<'PY'
import subprocess,sys
def frame(file):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", file,
             "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
blue=frame("blue.mp4")
assert len(blue) == 160*180*3
assert all(blue[i*3+2]>180 and blue[i*3]<75 for i in [500, 14015, 26333])
square=frame("square.mov")
assert len(square) == 180*180*3
def pixel(y):
    start=(y*180+90)*3
    return square[start:start+3]
assert pixel(30)[2] > 170 and pixel(150)[0] > 170, (pixel(30),pixel(150))
print("PASS independent decoded crop dimensions and colors in landscape and rotated portrait")
PY
