#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=${0:A:h:h}
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-timeline.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
for color in red blue lime; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i "color=${color}:s=320x180:r=25:d=4" \
      -an -c:v libx264 -g 25 -bf 0 -threads 2 "$color.mp4"
done
shasum -a 256 *.mp4 > before
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -j 5 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/TimelineInteractionChecks.swift" -o check
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check
shasum -a 256 -c before
