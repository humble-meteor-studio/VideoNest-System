#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-enhanced.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session Batch
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=320x180:r=25:d=12" \
    -f lavfi -i "sine=f=440:r=48000:d=12" -c:v libx264 -threads 2 -g 25 -bf 0 -c:a aac Sample.mp4
"$ff" -nostdin -loglevel error -n -i Sample.mp4 -c copy Alternate.mkv
shasum -a 256 Sample.mp4 Alternate.mkv > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/EnhancedEditChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check
./check restore
shasum -a 256 -c before
python3 - "$ff" <<'PY'
import pathlib, subprocess, sys
def frame(video, t):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-v", "error", "-ss", str(t), "-i", str(video),
        "-vf", "scale=32:18", "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
originals = [frame("Sample.mp4", t + .4) for t in (8, 0, 4, 2, 6)]
def closest(value):
    assert len(value) == 32 * 18 * 3
    return min(range(5), key=lambda k: sum(abs(a-b) for a,b in zip(value, originals[k])))
for number, path in enumerate(sorted(pathlib.Path("Batch").glob("*.mp4"))):
    assert closest(frame(path, .4)) == closest(frame("Joined.mp4", number+.4)) == number
assert len(list(pathlib.Path("Batch").glob("*.mp4"))) == 5
print("PASS independent decoded frame order in five separate files and the joined sequence")
PY
