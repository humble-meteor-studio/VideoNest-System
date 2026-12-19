#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# zsh Tests/Review80.sh TEST_FFMPEG PLAYERCORE_DIR NEW_RESULTS_DIRECTORY
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -f "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
ff=${1:A}
core=${2:A}
results=${3:A}
tests=${0:A:h}
mkdir -p "$results"
cd "$results"
mkdir home profile tmp
export HOME=$results/home CFFIXED_USER_HOME=$results/home VIDEONEST_REGRESSION_DIR=$results/profile TMPDIR=$results/tmp/ NSUnbufferedIO=YES
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/Review80.* > checks.sha256
python3 "$tests/Review80.py" "$ff" create
shasum -a 256 A/* B/* C/* Selection/* NTSC.mov VFR.mov > originals.sha256
name=vn-review80-$(uuidgen)
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Review80.swift" -o "$name"
"./$name" | tee results.log
python3 "$tests/Review80.py" "$ff" verify | tee -a results.log
shasum -a 256 -c originals.sha256 | tee -a results.log
