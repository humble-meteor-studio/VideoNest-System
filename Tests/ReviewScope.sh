#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
ff=${1:A}
cd "${0:A:h:h}"
d=$(mktemp -d "${TMPDIR:-/tmp}/vn-scope.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
mkdir "$d"/{home,tmp,session}
"$ff" -loglevel error -f lavfi -i testsrc2=s=480x270:r=30:d=8 -f lavfi -i sine=d=8 -c:v libx264 -preset ultrafast -c:a aac "$d/test.mp4"
"$ff" -v error -nostdin -i "$d/test.mp4" -c copy "$d/test.mkv"
"$ff" -v error -nostdin -i "$d/test.mp4" -vf scale=320:180 -c:v libx264 -preset ultrafast -an "$d/small.mp4"
"$ff" -v error -nostdin -i "$d/test.mp4" -map 0:v -map 0:a -map 0:a -c copy -strict -2 -c:a:1 dca -ar:a:1 48000 "$d/alt.mov"
sources=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
xcrun swiftc -j 3 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$d/modules" \
 "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "${0:A:h}/ReviewScope.swift" -o "$d/probe"
export HOME="$d/home" CFFIXED_USER_HOME="$d/home" TMPDIR="$d/tmp/" VIDEONEST_REGRESSION_DIR="$d/session"
"$d/probe" "$d/test.mp4" "$d/tmp/Videos"
