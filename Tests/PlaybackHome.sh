#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { print -u2 "Pass a local synthetic MP4 of at least two seconds."; exit 2; }
input=${1:A}
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-home.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{home,tmp,session}
files=(Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift Sources/Nest360/*.swift)
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)files:#*/(VideoNestApp|VideoContextMenu).swift}" Tests/PlaybackHomeChecks.swift -o "$scratch/check"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$input" "$scratch/files"
