#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-input.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
# Frame number as 12 bars, read independently from the exported pixels below.
for fps in 25 60; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=192x96:r=$fps:d=60,geq=lum='16+219*gt(bitand(N,pow(2,floor(X/16))),0)':cb=128:cr=128" \
      -an -c:v libx264 -threads 2 -g "$fps" -bf 0 "Sample$fps.mp4"
done
shasum -a 256 Sample*.mp4 > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -O -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/PrecisionInput.swift" -o check
./check
shasum -a 256 -c before
python3 - "$ff" <<'PY'
import subprocess, sys
for file, expected in (("Joined.mp4", [*range(250,500), *range(1000,1250)]), ("One.mp4", [600])):
    data = subprocess.check_output([sys.argv[1], "-nostdin", "-v", "error", "-i", file, "-vf",
                                    "scale=12:1:flags=neighbor", "-fps_mode", "passthrough",
                                    "-f", "rawvideo", "-pix_fmt", "gray", "-"])
    frames = [sum((byte > 128) << i for i, byte in enumerate(data[x:x+12])) for x in range(0, len(data), 12)]
    assert frames == expected, (file, len(frames), [(i,a,b) for i,(a,b) in enumerate(zip(expected,frames)) if a!=b][:6])
    print("PASS", file, len(frames), "frames independently decoded, all IDs verified")
PY
