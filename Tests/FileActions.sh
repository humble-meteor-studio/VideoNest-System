#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { print -u2 "Usage: $0 /path/to/ffmpeg"; exit 2; }
root=$(cd "$(dirname "$0")"/.. && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-file-actions.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{home,tmp,session}
"$1" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x240:r=25 -t 7 -c:v libx264 -threads 2 -g 25 "$scratch/clip.mp4"
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
sources=("${(@)sources:#*/VideoContextMenu.swift}")
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/VideoNestApp.swift}" "$root/Tests/FileActions.swift" -o "$scratch/check"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
"$scratch/check" "$scratch/clip.mp4" "$scratch/tmp/Videos"
