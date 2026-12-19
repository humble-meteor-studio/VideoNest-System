#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Set VN_CONTROLS_UI=1 to run the transparent window interaction test instead. FFmpeg is only used to generate silent fixtures with and without AAC.
# Add VN_DROP_UI=1 for AppKit file/folder drops. VN_SYSTEM_CONTROLS=1
# briefly opens and closes Picture in Picture and checks route-picker wiring.
set -euo pipefail
(( $# == 1 || $# == 2 )) && [[ -x "$1" ]] || {
    print -u2 "Usage: $0 /path/to/ffmpeg [ONE-R-lens-00.insv]"
    exit 2
}
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-transport.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{clips,home,tmp,session}
if (( $# == 2 )); then
    sourceFile=${2:A}
    name=${sourceFile:t}
    [[ "$name" == VID_*_00_*.insv ]] || { print -u2 "Expected the original lens 00 filename."; exit 2; }
    other=${name/_00_/_10_}
    preview=${name/_00_/_11_}
    preview=${preview/VID_/LRV_}
    mkdir "$scratch/clips/camera"
    cp -X "$sourceFile" "${sourceFile:h}/$other" "$scratch/clips/camera/"
    if [[ -f "${sourceFile:h}/$preview" ]]; then
        cp -X "${sourceFile:h}/$preview" "$scratch/clips/camera/"
    fi
fi
cd "$scratch"
cp -X "$root/Sources/Nest360/Sphere.metal" .
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=480x270:rate=25:duration=10 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=10 \
    -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 -c:a aac clips/native.mp4 \
    -c:v libx265 -preset veryfast -pix_fmt yuv420p -c:a aac \
    -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' clips/direct.mkv
"$ff" -nostdin -loglevel error -n -i clips/direct.mkv -map 0:v:0 -c copy clips/silent.mkv
"$ff" -nostdin -loglevel error -n -i clips/native.mp4 -map 0:a:0 -c copy clips/sound.m4a
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
# Swift uses basenames to distinguish private declarations.
if [[ ${VN_CONTROLS_UI:-0} == 1 ]]; then
    cp -X "$root/Tests/PlayerInteraction.swift" PlayerTransportChecks.swift
else
    cp -X "$root/Tests/PlayerTransport.swift" PlayerTransportChecks.swift
fi
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" PlayerTransportChecks.swift -o "$scratch/check"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$scratch/clips"
