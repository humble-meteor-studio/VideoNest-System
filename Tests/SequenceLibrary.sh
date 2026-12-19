#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceLibrary.sh /path/to/ffmpeg
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-library.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
    (cd "$root"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > source.sha256
    (cd "${core:h}"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > module-source.sha256
    cmp source.sha256 module-source.sha256
    { print '@testable import PlayerCore'; cat "$root/Tests/SequenceLibraryChecks.swift"; } > Probe.swift
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
else
    cp -R "$root"/Sources .
    cp "$root"/Tests/SequenceLibraryChecks.swift .
    sources=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
    xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" SequenceLibraryChecks.swift -o check
fi
mkdir home tmp session clips clips/second assets
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=3 \
    -c:v libx264 -threads 2 -g 25 -bf 2 clips/source.mov
cp clips/source.mov clips/second/extra.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i anullsrc=r=48000:cl=stereo:d=1 -c:a pcm_s16le assets/music.wav
"$ff" -nostdin -loglevel error -n -i clips/source.mov -frames:v 1 -threads 1 assets/still.png
ln -s "$scratch/clips/source.mov" clips/alias.mov
shasum -a 256 clips/source.mov clips/second/extra.mov assets/* > before.sha256
./check
shasum -a 256 -c before.sha256
