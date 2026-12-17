#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the app delegate with disposable media and an isolated review profile.
set -euo pipefail
(( $# == 1 || $# == 2 )) && [[ -x "$1" ]] || {
    print -u2 "Usage: $0 /path/to/ffmpeg [ONE-R-lens-00.insv]"
    exit 2
}
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-menu.XXXXXXXX")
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

"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=480x270:rate=25:duration=10 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=10 \
    -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 -c:a aac clips/native.mp4 \
    -c:v libx265 -preset veryfast -pix_fmt yuv420p -c:a aac \
    -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' clips/direct.mkv
"$ff" -nostdin -loglevel error -n -i clips/direct.mkv -map 0:v:0 -c copy clips/silent.mkv
print '1\n00:00:00,000 --> 00:00:02,000\nTest' > clips/native.srt
"$ff" -nostdin -loglevel error -n -i clips/native.mp4 -map 0:v -map 0:a -map 0:a -c copy \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=swe clips/tracks.mp4
cd "$root"
app="$scratch/MenuCheck.app"
c="$app/Contents"
mkdir -p "$c"/{MacOS,Resources}
xcrun swiftc -j 4 -swift-version 6 -D BRIDGE_TEST -parse-as-library -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
    Sources/Nest360/*.swift Tests/VideoMenu.swift -o "$c/MacOS/VideoNest"
cp -X Sources/Nest360/Sphere.metal "$c/Resources/"
cp -X Info.plist "$c/Info.plist"
plutil -remove CFBundleDocumentTypes "$c/Info.plist"
plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.tests.menu "$c/Info.plist"
codesign --force --sign - "$app"
touch "$scratch/output.log"
# System open panels need the regular macOS home for their remote service.
# The separate test bundle and review directory still isolate app data.
environment=(--env HOME="$scratch/home" --env CFFIXED_USER_HOME="$scratch/home" --env TMPDIR="$scratch/tmp/")
if [[ "${VN_OPEN_PANEL:-0}" == 1 ]]; then
    environment=(--env VN_OPEN_PANEL=1)
fi
open -nW --stderr "$scratch/output.log" "${environment[@]}" --env VIDEONEST_REGRESSION_DIR="$scratch/session" \
    --env VN_MENU_FULLSCREEN="${VN_MENU_FULLSCREEN:-0}" --env VN_BRIDGE_FOLDER="$scratch/clips" "$app"
cat "$scratch/output.log"
[[ -f "$scratch/session/complete" ]]
