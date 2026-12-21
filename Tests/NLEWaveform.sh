#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/NLEWaveform.sh /path/to/ffmpeg. No playback or microphone input.
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-envelope.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,WaveformCache}.swift Tests/NLEWaveform.swift)
shasum -a 256 "${files[@]}" Tests/NLEWaveform.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
"$ff" -nostdin -loglevel error -n -f lavfi -i color=c=black:s=64x48:r=1:d=1 \
    -f lavfi -i "sine=f=440:r=48000:d=1,volume='if(lt(t,0.5),4,0)':eval=frame" \
    -f lavfi -i "anullsrc=r=48000:cl=mono:d=1" -map 0:v -map 1:a -map 2:a \
    -c:v libx264 -threads 1 -c:a alac seed.mov
"$ff" -nostdin -loglevel error -n -stream_loop 3599 -i seed.mov -map 0 -c copy -t 3600 hour.mov
shasum -a 256 hour.mov > original
./check
shasum -a 256 -c original
