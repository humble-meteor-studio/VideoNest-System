#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-play.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
"$ff" -nostdin -loglevel error -n -f lavfi \
    -i "nullsrc=s=384x192:r=25:d=1,geq=lum='16+219*gt(bitand(N+1,pow(2,floor(X/64))),0)':cb=128:cr=128" \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=1 -c:v libx264 -threads 2 -g 25 -bf 2 -c:a pcm_s16le source.mov
shasum -a 256 source.mov > before.sha256
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,Playback}.swift "$src"/Camera/ExportDestination.swift \
    "$tests/NLEPlaybackChecks.swift" -o check
./check
shasum -a 256 -c before.sha256
