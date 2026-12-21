#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -f "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
ff=${1:A}
core=${2:A}
out=${3:A}
tests=${0:A:h}
mkdir "$out"
cd "$out"
mkdir home tmp profile modules
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
for clip color in A red B blue C yellow; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i "color=c=${color}:s=320x180:r=25:d=4" -an -c:v libx264 -preset ultrafast -threads 2 "$clip.mp4"
done
printf 'invalid movie' >D.mp4
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/WatchSurface80.swift" -o watch-test
./watch-test
