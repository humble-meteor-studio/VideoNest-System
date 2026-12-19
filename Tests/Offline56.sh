#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=/path/to/core zsh Tests/Offline56.sh /path/to/ffmpeg new-report-directory
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" && -d "$VN_ENTRY_CORE" ]] || exit 2
out=${2:A}
ff=${1:A}
core=${VN_ENTRY_CORE:A}
tests=${0:A:h}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn-off56.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Offline56.swift" -o check
for rate in 25 30; do
    "$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=$rate:d=2 -f lavfi -i sine=f=320:d=2:r=48000 -c:v libx264 -preset ultrafast -threads 2 -g "$rate" -bf 0 -c:a pcm_s16le "clip$rate.mov"
done
shasum -a 256 clip*.mov > originals
./check | tee "$out/results.log"
"$ff" -v error -xerror -nostdin -i range.mov -map 0:v:0 -map 0:a:0 -f null -
shasum -a 256 -c originals | tee -a "$out/results.log"
