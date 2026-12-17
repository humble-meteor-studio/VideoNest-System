#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Optional, muted integration test on an Apple silicon Mac. A local FFmpeg
# with libx265 is used only to create synthetic clips and independent hashes.
# Set VN_EXTENDED=1 for a minute of continuous playback with delayed audio.
set -euo pipefail
(( $# == 1 )) && [[ -x "$1" ]] || { print -u2 "Pass the path to a full FFmpeg executable."; exit 2; }
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-hevc.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
for depth in 8 10; do
    pix=yuv420p
    if [[ $depth == 10 ]]; then pix=yuv420p10le; fi
    "$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=640x360:rate=25:duration=12 \
        -f lavfi -i sine=frequency=440:sample_rate=48000:duration=12 \
        -c:v libx265 -preset veryfast -pix_fmt "$pix" \
        -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' \
        -c:a aac -ac 2 "main$depth.mkv"
done
if [[ ${VN_EXTENDED:-0} == 1 ]]; then
    "$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=480x270:rate=25:duration=64 \
        -itsoffset 0.32 -f lavfi -i sine=sample_rate=48000:frequency=711:duration=63.68 \
        -c:v libx265 -preset veryfast -pix_fmt yuv420p \
        -x265-params 'log-level=error:keyint=50:min-keyint=50:scenecut=0:open-gop=0:bframes=3:pools=2' \
        -c:a aac -ac 2 delayed.mkv
fi
"$ff" -nostdin -loglevel error -n -i main8.mkv -map 0:v:0 -c copy silent.mkv
for clip in main8 main10 silent; do
    "$ff" -nostdin -loglevel error -n -i "$clip.mkv" -map 0:v:0 -vf extractplanes=y \
        -fps_mode passthrough -f framehash -hash sha256 "$clip.hash"
done
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/HEVCPlaybackChecks.swift" -o "$scratch/check"
mkdir "$scratch"/{home,tmp,session}
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$scratch"
