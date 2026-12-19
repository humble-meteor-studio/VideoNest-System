#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SceneExport.sh /path/to/ffmpeg
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-scenes.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
    { print '@testable import PlayerCore'; cat "$root"/Tests/SceneExport.swift; } > Probe.swift
    xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
else
    sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
    xcrun swiftc -O -j 6 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root"/Tests/SceneExport.swift -o check
fi
mkdir home tmp session parts alternate
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES VIDEONEST_REGRESSION_DIR="$scratch/session"
python3 "$root"/Tests/SceneExport.py "$ff" create
./check seed
./check resume
python3 "$root"/Tests/SceneExport.py "$ff" verify
