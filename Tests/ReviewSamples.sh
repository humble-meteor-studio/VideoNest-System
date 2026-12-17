#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { print -u2 "Pass a local MP4 test clip of 4 to 12 seconds."; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-review-samples.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/ReviewSamples.swift" -o "$scratch/check"
mkdir "$scratch"/{home,tmp,session,clips}
cp "${1:A}" "$scratch/clips/A.mp4"
cp "${1:A}" "$scratch/clips/B.mp4"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$scratch/clips"
