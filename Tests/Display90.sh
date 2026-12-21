#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Pass PlayerCore from Tests/Core80.sh, synthetic MP4 with sound, a new output directory, and optional synthetic MKV.
# Append AVI and a directory of paired synthetic .insv files for route-switch checks only.
set -euo pipefail
umask 077
[[ ( $# == 3 || $# == 4 || $# == 6 ) && -f "$1/libPlayerCore.dylib" && -f "$2" && ! -e "$3" ]] || exit 2
core=${1:A}
clip=${2:A}
results=${3:A}
tests=${0:A:h}
mkdir "$results"
scratch=$(mktemp -d "$results/vn-screen.XXXXXXXX")
mkdir "$scratch"/{session,home,tmp,clips}
cp "$clip" "$scratch/clips/A.mp4"
cp "$clip" "$scratch/clips/B.mp4"
if [[ $# -ge 4 ]]; then cp "$4" "$scratch/clips/C.mkv"; fi
if [[ $# == 6 ]]; then
    cp "$5" "$scratch/clips/D.avi"
    cp "$6"/VID*.insv "$scratch/clips/"
    mkdir -p "$scratch/Probe.app/Contents/"{MacOS,Resources}
    cp -X "$tests/../Sources/Nest360/Sphere.metal" "$scratch/Probe.app/Contents/Resources/"
    echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>probe</string><key>CFBundleIdentifier</key><string>app.humblemeteor.videonest.DualProbe</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$scratch/Probe.app/Contents/Info.plist"
fi
shasum -a 256 "$scratch/clips/"* > "$results/originals.sha"
shasum -a 256 "$tests"/Display90.{swift,sh} "$core/libPlayerCore.dylib" > "$results/probe.sha"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
  -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Display90.swift" -o "$scratch/probe"
bin="$scratch/probe"
if [[ $# == 6 ]]; then
    bin="$scratch/Probe.app/Contents/MacOS/probe"
    mv "$scratch/probe" "$bin"
fi
cd "$results"
env HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" VIDEONEST_REGRESSION_DIR="$scratch/session" \
    TMPDIR="$scratch/tmp/" VN_DISPLAY_RUN="$scratch" NSUnbufferedIO=YES "$bin" | tee "$results/display.log"
shasum -a 256 -c originals.sha | tee -a display.log
