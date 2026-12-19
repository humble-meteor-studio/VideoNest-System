#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Foreground test. Moves only generated clips to the Trash and undoes each move.
set -euo pipefail
[[ $# == 1 || ( $# == 2 && "$2" == --fullscreen ) ]] && [[ -x "$1" ]] || {
    print -u2 "Usage: $0 /path/to/ffmpeg [--fullscreen]"; exit 2
}
ff=${1:A}
cd "${0:A:h:h}"
scratch=$(mktemp -d /private/tmp/vn-focus.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
app="$scratch/Focus.app"
mkdir -p "$app/Contents/MacOS" "$scratch"/{clips,session,home,tmp}
"$ff" -nostdin -loglevel error -n -f lavfi -i color=c=black:s=640x360:r=25:d=30 \
    -c:v libx264 -preset ultrafast -pix_fmt yuv420p -g 25 "$scratch/source.mp4"
for n in 1 2 3; do cp -X "$scratch/source.mp4" "$scratch/clips/Focus-$n-${scratch:t}.mp4"; done
xcrun swiftc -j 4 -swift-version 6 -D BRIDGE_TEST -parse-as-library -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
    Sources/Nest360/*.swift Tests/TrashFocus.swift -o "$app/Contents/MacOS/VideoNest"
cp -X Info.plist "$app/Contents/Info.plist"
plutil -remove CFBundleDocumentTypes "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.humblemeteor.videonest.tests.focus "$app/Contents/Info.plist"
codesign --force --sign - "$app"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export VIDEONEST_REGRESSION_DIR="$scratch/session" VN_BRIDGE_FOLDER="$scratch/clips"
export VN_FOCUS_FULLSCREEN="${2:-}"
open -nW --stdout "$scratch/results" --stderr "$scratch/errors" \
    --env HOME="$HOME" --env CFFIXED_USER_HOME="$CFFIXED_USER_HOME" --env TMPDIR="$TMPDIR" \
    --env VIDEONEST_REGRESSION_DIR="$VIDEONEST_REGRESSION_DIR" --env VN_BRIDGE_FOLDER="$VN_BRIDGE_FOLDER" \
    --env VN_FOCUS_FULLSCREEN="$VN_FOCUS_FULLSCREEN" "$app"
cat "$scratch/results"
grep -q '^PASS explicit search' "$scratch/results"
