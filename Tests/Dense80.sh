#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=/path/to/core zsh Tests/Dense80.sh /path/to/ffmpeg new-report-directory
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" && -d "$VN_ENTRY_CORE" ]] || exit 2
out=${2:A}
ff=${1:A}
core=${VN_ENTRY_CORE:A}
tests=${0:A:h}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn70-regression.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Dense80.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=25:d=1 -f lavfi -i sine=f=320:d=1:r=48000 -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le source.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=270x480:r=25:d=1 -c:v libx264 -preset ultrafast -threads 2 vertical.mp4
./check | tee "$out/results.log" || { for frame in *.png(N); do cp "$frame" "$out"; done; exit 1; }
cp *.png "$out"
