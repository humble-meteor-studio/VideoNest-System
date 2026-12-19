#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
here=$0:A:h
core=$1:A
ff=$2:A
scratch=$(mktemp -d /private/tmp/vn-quality.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$here/Quality56.swift" -o quality
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=5 -f lavfi -i sine=f=320:d=5:r=48000 -f lavfi -i sine=f=640:d=5:r=48000 -map 0:v -map 1:a -map 2:a -c:v libx264 -threads 2 -c:a pcm_s16le a.mov
"$ff" -nostdin -loglevel error -n -i a.mov -t 3 -c copy b.mov
"$ff" -nostdin -loglevel error -n -i a.mov -t 1 -c:v libx265 -preset veryfast -x265-params 'log-level=error:pools=2' -c:a aac m.mkv
shasum -a 256 a.mov b.mov m.mkv > originals
./quality
shasum -c originals
