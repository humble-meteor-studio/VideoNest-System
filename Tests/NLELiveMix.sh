#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Muted video transport, isolated PCM fixtures. No UI, input devices or user files.
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
tests=${0:A:h}
src=$tests/../Sources/VideoNest
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-live-mix.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=5 \
    -f lavfi -i "aevalsrc=0.25|-0.125:s=48000:d=5" \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le source.mov
shasum -a 256 source.mov > before.sha256
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,Playback,Operations,TrackControls}.swift "$src"/Camera/ExportDestination.swift \
    "$tests/NLELiveMixChecks.swift" -o check
./check
shasum -a 256 -c before.sha256
