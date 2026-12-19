#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/PlayerEntry.sh /path/to/ffmpeg NEW_REPORT_DIR [SOURCE_ROOT]
# Run on an active Mac. Uses silent generated clips and isolated profiles.
# The start panel uses local mouse events and injected file picker results.
# No app is installed or registered. Check Finder open events independently.
# Optional VN_ENTRY_CORE points to a trusted local PlayerCore directory
# beside its Sources snapshot. Their Swift manifest must match SOURCE_ROOT.
set -euo pipefail
umask 077
(( $# == 2 || $# == 3 )) && [[ -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
report=${2:A}
root=${3:-${tests:h}}
mkdir -p "$report"
# Use /tmp consistently. File URLs may otherwise alternate between the
# /private/tmp spelling of a new directory and /tmp after it is created.
scratch=$(mktemp -d /tmp/vn-entry.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cp -R "$root/Sources" "$scratch/"
cd "$scratch"
find Sources -name '*.swift' -exec shasum -a 256 {} + | sort > "$report/source.sha256"
shasum -a 256 "$tests"/PlayerEntry*{.swift,.sh} > "$report/instrument.sha256"
files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
compiler=(-O -swift-version 6 -target arm64-apple-macosx27.0)
if [[ -f Sources/VideoNest/SceneCollection.swift ]]; then compiler+=(-D VN_SCENE_RETURN); fi
core="$scratch/core"
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    [[ $VN_ENTRY_CORE == /* ]] || exit 2
    core=${VN_ENTRY_CORE:A}
    (cd "${core:h}"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > "$report/module-source.sha256"
    cmp "$report/source.sha256" "$report/module-source.sha256"
    compiler+=(-module-cache-path "$core/modules")
else
    mkdir "$core"
    compiler+=(-module-cache-path "$scratch/modules")
    xcrun swiftc "${compiler[@]}" -j 5 -enable-testing -emit-library -emit-module -module-name PlayerCore \
        -emit-module-path "$core/PlayerCore.swiftmodule" "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" \
        -o "$core/libPlayerCore.dylib"
fi
shasum -a 256 "$core/libPlayerCore.dylib" > "$report/module.sha256"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=25:d=18 \
    -an -c:v libx264 -preset ultrafast -g 25 M.mp4
"$ff" -nostdin -loglevel error -n -i M.mp4 -f lavfi -i anullsrc=r=48000:cl=stereo:d=8 \
    -map 0:v:0 -map 1:a -map 1:a -t 8 -c:v copy -c:a aac -metadata:s:a:0 language=eng \
    -metadata:s:a:1 language=swe two.mp4
shasum -a 256 M.mp4 two.mp4 > "$report/media.sha256"
for name in PlayerEntry PlayerEntryReturn PlayerEntryWelcome; do
    out="$scratch/$name"
    mkdir -p "$out"/{home,tmp,session}
    { print '@testable import PlayerCore'; cat "$tests/$name.swift"; } > "$out/Probe.swift"
    xcrun swiftc "${compiler[@]}" -parse-as-library -I "$core" -L "$core" -lPlayerCore "$out/Probe.swift" -o "$out/check"
    sample="$scratch/M.mp4"
    if [[ $name == PlayerEntryReturn ]]; then sample="$scratch/two.mp4"; fi
    HOME="$out/home" CFFIXED_USER_HOME="$out/home" TMPDIR="$out/tmp/" VIDEONEST_REGRESSION_DIR="$out/session" \
        "$out/check" "$sample" "$out/tmp/Videos" 2>&1 | tee "$report/$name.log"
    grep -qx "PASS completed $name" "$report/$name.log"
done
shasum -a 256 -c "$report/media.sha256"
