#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# prepare NEW_DIR REFERENCE CANDIDATE
# media   DIR FFMPEG SECONDS
# run     DIR SECONDS NAME BUILD SIDE SWITCHES
set -euo pipefail
tests=${0:A:h}
out=${2:A}
case $1 in
prepare)
    [[ $# == 4 && ! -e $out ]] || exit 2
    mkdir -p "$out"
    shasum -a 256 "$tests"/PlayerGraphics.{sh,swift,py} > "$out/instrument.sha256"
    for build in ref36 b46; do
        root=${3:A}
        [[ $build == b46 ]] && root=${4:A}
        mkdir "$out/$build"
        cd "$out/$build"
        git -C "$root" rev-parse HEAD > revision
        cp -R "$root/Sources" .
        find Sources -name '*.swift' -exec shasum -a 256 {} + | sort > source.sha256
        (cd "$root"; shasum -a 256 -c "$out/$build/source.sha256") > source-check.log
        python3 "$tests/PlayerGraphics.py" instrument
        files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
        xcrun swiftc -O -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" \
            "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/PlayerGraphics.swift" -o check
        shasum -a 256 check Sources/VideoNest/HEVC{Playback,View}.swift > build.sha256
    done ;;
media)
    [[ $# == 4 && -x $3 && $4 == <1-3600> ]] || exit 2
    ff=${3:A}
    cd "$out"
    mkdir "$4"
    cd "$4"
    mkdir clips
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=1280x720:r=25:d=10" \
        -f lavfi -i "anullsrc=r=48000:cl=stereo:d=10" -c:v libx264 -b:v 1250k -preset veryfast -threads 2 -g 25 -bf 0 -c:a aac clips/short.mp4
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=1280x720:r=25:d=10" \
        -an -c:v libx265 -preset veryfast -b:v 1250k -threads 2 \
        -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' picture.mp4
    "$ff" -nostdin -loglevel error -n -stream_loop $((4 + $4 / 10)) -i picture.mp4 \
        -f lavfi -i "anullsrc=r=48000:cl=stereo:d=$(($4 + 6))" -map 0:v:0 -map 1:a:0 \
        -frames:v $((($4 + 6) * 25)) -c:v copy -c:a aac -threads 1 long.mkv
    shasum -a 256 clips/short.mp4 long.mkv > media.sha256 ;;
run)
    [[ $# == 7 && $3 == <1-3600> && $4 != */* && ( $5 == ref36 || $5 == b46 ) ]] || exit 2
    cd "$out/$3"
    shasum -a 256 -c media.sha256
    dir=$PWD/$4
    mkdir "$dir"
    mkdir "$dir"/{home,tmp,session}
    (cd "$out/$5"; shasum -a 256 -c build.sha256)
    HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" VIDEONEST_REGRESSION_DIR="$dir/session" \
        caffeinate -di "$out/$5/check" "$PWD" "$3" "$7" "$6" > "$dir/run.log" 2>&1
    shasum -a 256 -c media.sha256
    python3 "$tests/PlayerGraphics.py" report "$dir/run.log" | tee "$dir/summary.txt" ;;
*) exit 2 ;;
esac
