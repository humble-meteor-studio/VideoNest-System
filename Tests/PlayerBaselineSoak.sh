#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/PlayerBaselineSoak.sh FFMPEG NEW_REPORT_DIR SOURCE_ROOT [SECONDS=3600] [SWITCHES=100]
set -euo pipefail
(( $# >= 3 && $# <= 5 )) || exit 2
tests=${0:A:h}
ff=${1:A}
out=${2:A}
root=${3:A}
duration=${4:-3600}
cycles=${5:-100}
[[ -x $ff && ! -e $out && $duration == <1-7200> && $cycles == <0-500> ]] || exit 2
mkdir -p "$out"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-player-soak.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cp -R "$root/Sources" "$scratch/"
cd "$scratch"
find Sources -name '*.swift' -exec shasum -a 256 {} + | sort > "$out/source.sha256"
shasum -a 256 "$tests"/PlayerBaselineSoak.{swift,sh} > "$out/instrument.sha256"
files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
xcrun swiftc -O -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/PlayerBaselineSoak.swift" -o "$scratch/check"
mkdir home tmp session clips
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=1280x720:r=25:d=10" \
    -f lavfi -i "sine=f=440:r=48000:d=10" -c:v libx264 -b:v 1250k -preset veryfast -threads 2 -g 25 -bf 0 -c:a aac clips/short.mp4
# Loop video alone. Looping an MP4 with AAC priming lengthens the final
# picture and audio packet of each repeat, invalidating the continuity test.
"$ff" -nostdin -loglevel error -n -i clips/short.mp4 -map 0:v:0 -an -c:v copy picture.mp4
"$ff" -nostdin -loglevel error -n -stream_loop $((duration/10 + 1)) -i picture.mp4 \
    -f lavfi -i "sine=f=440:r=48000:d=$((duration + 6))" -map 0:v:0 -map 1:a:0 \
    -t $((duration + 6)) -c:v copy -c:a aac -threads 1 long.mp4
shasum -a 256 clips/short.mp4 long.mp4 > "$out/media.sha256"
# Muted AVPlayer callbacks can contain silence. Decode the AAC track
# independently before timing playback and exclude only final packet padding.
"$ff" -nostdin -nostats -hide_banner -i long.mp4 -map 0:a:0 \
    -af "atrim=end=$((duration + 6)),astats=measure_perchannel=Zero_crossings:measure_overall=Number_of_samples" \
    -f null - 2> "$out/decoded-audio.log"
awk -v seconds=$((duration + 6)) '
    /Number of samples:/ { samples = $NF }
    /Zero crossings:/ { crossings = $NF }
    END {
        print "FIXTURE decodedFrames", samples, "zeroCrossings", crossings
        if (samples != seconds * 48000 || crossings < seconds * 880 - 2 || crossings > seconds * 880 + 2) exit 1
    }
' "$out/decoded-audio.log"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session" \
    "$scratch/check" "$scratch" "$duration" "$cycles" 2>&1 | tee "$out/run.log"
shasum -a 256 -c "$out/media.sha256"
