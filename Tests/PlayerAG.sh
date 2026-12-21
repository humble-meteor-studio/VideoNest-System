#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=... zsh Tests/PlayerAG.sh FFMPEG NEW_RESULTS ONE_R_LENS_00
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && ! -e "$2" && -f "$3" && -f "$VN_ENTRY_CORE/libPlayerCore.dylib" ]] || exit 2
ff=${1:A}
results=${2:A}
lens=${3:A}
name=${lens:t}
[[ "$name" == VID_*_00_*.insv ]] || exit 2
other=${name/_00_/_10_}
core=${VN_ENTRY_CORE:A}
tests=${0:A:h}
mkdir -p "$results"
scratch=$(mktemp -d /private/tmp/vn-ag-player.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile clips camera modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile NSUnbufferedIO=YES
cp -X "$lens" "${lens:h}/$other" camera/
cp -X "${tests:h}/Sources/Nest360/Sphere.metal" .
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=size=480x270:rate=25:duration=6 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=6 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 -c:a aac clips/Sample.mp4
cp clips/Sample.mp4 clips/Copy.mp4
shasum -a 256 clips/* camera/* > inputs.sha256
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/PlayerAG.* > "$results/checks.sha256"
flags=()
binary="$scratch/PlayerAG"
if [[ ${VN_AG_BASELINE:-0} == 1 ]]; then
    flags=(-D BASELINE)
else
    app="$scratch/Probe.app"
    binary="$app/Contents/MacOS/VideoNest"
    plist="$app/Contents/Info.plist"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp -X "${tests:h}/Info.plist" "$plist"
    plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.tests.ag "$plist"
    plutil -remove CFBundleDocumentTypes "$plist"
    plutil -insert VideoNestReleaseChannel -string "Local Test" "$plist"
    cp -X "${tests:h}/Brand/AppIcon.icns" "${tests:h}/Brand/cinema-skargard.jpg" "$app/Contents/Resources/"
fi
xcrun swiftc -parse-as-library "${flags[@]}" -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/PlayerAG.swift" -o "$binary"
if [[ ${VN_AG_BASELINE:-0} != 1 ]]; then codesign --force --sign - "$app"; fi
"$binary" "$results" | tee "$results/report.log"
shasum -a 256 -c inputs.sha256 | tee -a "$results/report.log"
