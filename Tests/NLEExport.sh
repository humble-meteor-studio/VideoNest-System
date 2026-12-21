#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-export-job.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=3 \
    -f lavfi -i sine=f=440:r=48000:d=3 -c:v libx264 -threads 2 -g 25 -bf 2 -ac 2 -c:a pcm_s16le source.mov
shasum -a 256 source.mov > before.sha256
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer}.swift "$src"/Camera/ExportDestination.swift \
    "$tests/NLEExportChecks.swift" -o check
./check
for movie in audio.mov render.mov; do
    "$ff" -nostdin -loglevel error -xerror -i "$movie" -map 0:a -c:a pcm_f32le -f f32le "$movie.pcm"
    [[ $(stat -f %z "$movie.pcm") == 384000 ]]
done
"$ff" -nostdin -loglevel error -xerror -i render.mov -map 0:v -f framemd5 frames
[[ $(grep -c '^0,' frames) == 25 ]]
shasum -a 256 -c before.sha256
"$ff" -nostdin -loglevel error -i frozen.mov -vn -ac 2 -f f32le sound.raw
[[ $(stat -f %z sound.raw) == $((73 * 1920 * 8)) ]]
echo "PASS 140160 decoded stereo samples"

for movie in mp4.mp4 part.mp4; do
    "$ff" -nostdin -loglevel error -xerror -i "$movie" -map 0:v -map 0:a -f null -
    "$ff" -nostdin -hide_banner -i "$movie" -t 0.1 -f null - 2>"$movie.log"
    grep -Eq 'Video: h264' "$movie.log"
    grep -Eq 'Audio: aac' "$movie.log"
done
"$ff" -nostdin -loglevel error -xerror -i mp4.mp4 -map 0:v -f framemd5 mp4frames
[[ $(grep -c '^0,' mp4frames) == 25 ]]
echo "PASS MP4 H.264 + AAC joined and separate, 25 video frames, incompatible extension rejected"
