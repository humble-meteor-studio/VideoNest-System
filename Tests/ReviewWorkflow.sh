#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { print -u2 "Pass a local MP4 clip of at least four seconds."; exit 2; }
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-review-flow.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$root/Tests/ReviewWorkflow.swift" -o "$scratch/check"
mkdir "$scratch"/{home,tmp,session}
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "${1:A}" "$scratch/tmp/Videos"
