#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
(( $# == 1 )) || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-comparison.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
ff=${1:A}
mkdir "$scratch/session"
media="$scratch/session"
print '1\n00:00:00,000 --> 00:00:01,000\nSubtitle' > "$media/sample.srt"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x240:r=25 \
    -f lavfi -i anullsrc=r=48000:cl=stereo -i "$media/sample.srt" -t 6 \
    -c:v libx264 -threads 2 -g 25 -c:a aac -c:s mov_text "$media/long.mp4"
"$ff" -nostdin -loglevel error -n -ss 1 -i "$media/long.mp4" -t 4 -sn -vf scale=160:120 \
    -c:v libx264 -threads 2 -c:a aac "$media/short.mp4"
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/DuplicateComparisonChecks.swift" -o "$scratch/check"
# Optional stress run. Compile once, isolate every playback session.
workers=${VIDEONEST_COMPARISON_WORKERS:-1}
rounds=${VIDEONEST_COMPARISON_ROUNDS:-1}
[[ $workers == [1-8] && $rounds == [1-8] ]] || exit 2
for ((round=1; round<=rounds; round++)); do
    jobs=()
    for ((i=1; i<=workers; i++)); do
        run="$scratch/$round-$i"
        mkdir -p "$run"/{home,tmp,media}
        cp "$media"/*.mp4 "$run/media/"
        HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/" \
            VIDEONEST_REGRESSION_DIR="$run/media" "$scratch/check" &
        jobs+=($!)
    done
    failed=0
    for job in "$jobs[@]"; do
        wait "$job" || failed=1
    done
    (( failed == 0 )) || exit 1
done
