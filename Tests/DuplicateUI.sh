#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 || ( $# == 2 && "$2" == --trash ) ]] || { print -u2 "Usage: $0 /path/to/ffmpeg [--trash]"; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-duplicate-ui.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
ff=${1:A}
mkdir "$scratch"/{home,tmp,session}
media="$scratch/clips"
mkdir "$media"
print '1\n00:00:00,000 --> 00:00:01,000\nSubtitle' > "$media/sample.srt"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x240:r=25 \
    -f lavfi -i anullsrc=r=48000:cl=stereo -i "$media/sample.srt" -t 6 \
    -c:v libx264 -threads 2 -g 25 -c:a aac -c:s mov_text "$media/long.mp4"
"$ff" -nostdin -loglevel error -n -i "$media/long.mp4" -sn -vf scale=160:120 \
    -c:v libx264 -threads 2 -c:a aac "$media/short.mp4"
cp "$media/long.mp4" "$media/second.mp4"
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/DuplicateUI.swift" -o "$scratch/check"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
if [[ "${2:-}" == --trash ]]; then
    mkdir "$scratch/comparison"
    cp "$media/long.mp4" "$scratch/comparison/A.mp4"
    cp "$media/short.mp4" "$scratch/comparison/B.mp4"
    "$ff" -nostdin -loglevel error -n -i "$media/long.mp4" -sn -vf scale=256:192 \
        -c:v libx264 -threads 2 -c:a aac "$scratch/comparison/C.mp4"
    "$scratch/check" "$media" --trash
else
    "$scratch/check" "$media"
fi
[[ -f "$media/completed" ]] || { print -u2 "Missing end-of-test marker"; exit 1; }
