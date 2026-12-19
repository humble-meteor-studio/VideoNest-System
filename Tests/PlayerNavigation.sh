#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/PlayerNavigation.sh /path/to/ffmpeg NEW_REPORT_DIR [SOURCE_ROOT]
# Run in an active desktop session. The AVKit host remains hidden. Both AAC
# tracks contain silence. Simulated input stays inside the test process.
set -euo pipefail
(( $# == 2 || $# == 3 )) && [[ -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
out=${2:A}
root=${3:-${tests:h}}
mkdir -p "$out"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-navigation.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cp -R "$root/Sources" "$scratch/"
cd "$scratch"
mkdir home tmp session clips
find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
shasum -a 256 "$tests"/PlayerNavigation.{swift,sh} > "$out/instrument.sha256"
files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
    (cd "${core:h}"; find Sources -type f -print0 | xargs -0 shasum -a 256 | sort) > "$out/module-source.sha256"
    cmp "$out/source.sha256" "$out/module-source.sha256"
    { print '@testable import PlayerCore'; cat "$tests/PlayerNavigation.swift"; } > Probe.swift
    xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
else
    xcrun swiftc -O -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$tests/PlayerNavigation.swift" -o check
fi
printf '1\n00:00:01,000 --> 00:00:03,000\nFirst\n\n2\n00:00:05,000 --> 00:00:07,000\nSecond\n\n' > clips/A.sv.srt
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=640x360:r=25:d=12 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=12 -i clips/A.sv.srt \
    -map 0:v -map 1:a -map 1:a -map 2:s -metadata:s:a:0 language=eng \
    -metadata:s:a:1 language=swe -metadata:s:s:0 language=eng \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a aac -c:s mov_text clips/A.mp4
"$ff" -nostdin -loglevel error -n -i clips/A.mp4 -map 0:v -c copy clips/B.mp4
shasum -a 256 clips/* > "$out/media.sha256"
HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session" \
    "$scratch/check" "$scratch/clips" 2>&1 | tee "$out/run.log"
shasum -a 256 -c "$out/media.sha256"
