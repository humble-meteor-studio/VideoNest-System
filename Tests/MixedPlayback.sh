#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 5 && -x "$1" && -f "$2" && -f "$3" && -f "$4" && -d "$5" ]] || {
    print -u2 "Pass decoder helper, silent MP4, silent AVI, ONE R lens 00 file and a writable log directory."
    exit 2
}
root=${0:A:h:h}
helper=${1:A}
clip=${2:A}
avi=${3:A}
master=${4:A}
logs=${5:A}
name=${master:t}
[[ "$name" == VID_*_00_*.insv ]] || exit 2
lens=${name/_00_/_10_}
proxy=${name/_00_/_11_}
proxy=${proxy/VID_/LRV_}
scratch=$(mktemp -d /private/tmp/vn-mixed.XXXXXXXX)
fixture=$(mktemp -d "$HOME/Library/Caches/vn-fixture.XXXXXXXX")
trap 'rm -rf -- "$scratch" "$fixture"' EXIT
cd "$root"
"$helper" --inventory | diff -u Decoder/release.txt -
mkdir -p "$scratch"/{home,tmp} "$fixture"/{session,clips}
app="$scratch/Mixed.app"
c="$app/Contents"
mkdir -p "$c"/{MacOS,Helpers,Resources}
swiftc -j 4 -swift-version 6 -D BRIDGE_TEST -parse-as-library -target arm64-apple-macosx27.0 \
    -module-cache-path "$logs/modules" Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift \
    Tests/Camera/Bridge.swift -o "$c/MacOS/VideoNest"
cp -X Sources/Nest360/Sphere.metal "$c/Resources/"
cp -X "$helper" "$c/Helpers/AVIDecoder"
cp -X Info.plist "$c/Info.plist"
plutil -remove CFBundleDocumentTypes "$c/Info.plist"
plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.tests.mixed "$c/Info.plist"
codesign --force --sign - "$app"
cp -X "$clip" "$fixture/clips/A.mp4"
cp -X "$avi" "$fixture/clips/Z.avi"
for member in "$name" "$lens" "$proxy"; do
    cp -X "${master:h}/$member" "$fixture/clips/"
done
touch "$scratch/results" "$scratch/errors"
open -nW --stdout "$scratch/results" --stderr "$scratch/errors" \
    --env HOME="$scratch/home" --env CFFIXED_USER_HOME="$scratch/home" --env TMPDIR="$scratch/tmp/" \
    --env VIDEONEST_REGRESSION_DIR="$fixture/session" --env VN_BRIDGE_FOLDER="$fixture/clips" \
    --env NSUnbufferedIO=YES "$app"
cp "$scratch/errors" "$logs/mixed-errors.log"
cp "$scratch/results" "$logs/mixed.log"
cat "$logs/mixed.log"
grep -q '^PASS mixed playback' "$logs/mixed.log"
