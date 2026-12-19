#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 2 && -f "$1" && -d "$2/Sources" ]] || { print -u2 "Pass a small synthetic MP4 and a build 31 source directory."; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-visual-bench.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
for version in original grid; do
    sourceRoot="$root"
    defines=()
    if [[ $version == original ]]; then
        sourceRoot="${2:A}"
        defines=(-D VISUAL_BASELINE)
    fi
    files=("$sourceRoot"/Sources/VideoNest/*.swift "$sourceRoot"/Sources/VideoNest/Camera/*.swift "$sourceRoot"/Sources/Nest360/*.swift)
    xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
        "${defines[@]}" "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/VisualBenchmark.swift" -o "$scratch/$version"
    for count in 100 1000 10000; do
        run="$scratch/$version-$count"
        mkdir -p "$run"/{home,tmp,session}
        print "$version"
        HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/" VIDEONEST_REGRESSION_DIR="$run/session" \
            "$scratch/$version" "$run" "$count" "${1:A}"
    done
done
