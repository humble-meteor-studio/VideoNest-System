#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SceneAnalysis.sh /path/to/ffmpeg [optional-scratch-volume-directory]
set -euo pipefail
[[ $# -ge 1 && $# -le 2 && -x "$1" ]] || exit 2
ff=${1:A}
scratch=$(mktemp -d "${2:-${TMPDIR:-/tmp}}/vn-analysis.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "${0:A:h:h}"
files=(Sources/VideoNest/{NLEModel,Analysis77,Ramp77,StudioMotion77,NLEImport,SceneAnalysis}.swift Tests/SceneAnalysisChecks.swift)
shasum -a 256 "${files[@]}" Tests/SceneAnalysis.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=black:s=320x180:r=25:d=1" \
    -f lavfi -i "color=red:s=320x180:r=25:d=2" -f lavfi -i "testsrc2=s=320x180:r=25:d=3" \
    -f lavfi -i "sine=f=500:r=48000:d=7,volume='if(between(t,1,6),2,0)':eval=frame" \
    -filter_complex "[0:v][1:v][2:v][0:v]concat=n=4:v=1:a=0[v]" -map '[v]' -map 3:a \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a alac source.mov
"$ff" -nostdin -loglevel error -n -i source.mov -vf scale=160:90 -c:v libx264 -threads 2 \
    -preset ultrafast -g 25 -bf 0 -c:a copy small.mov
"$ff" -nostdin -loglevel error -n -ss 1 -i source.mov -t 5 -c copy left.mov
"$ff" -nostdin -loglevel error -n -ss 3 -i source.mov -t 4 -c copy right.mov
cp source.mov exact.mov
head -c 512 source.mov > incomplete.mov
shasum -a 256 *.mov > original
./check
shasum -a 256 -c original
