#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceDependencies.sh /path/to/ffmpeg
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-dependencies.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
    (cd "$root"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > source.sha256
    (cd "${core:h}"; find Sources -name '*.swift' -exec shasum -a 256 {} + | sort) > module-source.sha256
    cmp source.sha256 module-source.sha256
    { print '@testable import PlayerCore'; cat "$root/Tests/SequenceDependencyChecks.swift"; } > Probe.swift
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
else
    sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
    xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root"/Tests/SequenceDependencyChecks.swift -o check
fi
mkdir home tmp session copies archive
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=3 \
    -c:v libx264 -threads 2 -g 25 -bf 2 source.mov
cp source.mov copies/source.mov
shasum -a 256 source.mov copies/source.mov > before.sha256
./check
shasum -a 256 -c before.sha256
