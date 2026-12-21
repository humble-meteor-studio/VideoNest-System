#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -s "$1/core/libPlayerCore.dylib" ]] || exit 2
tests=${0:A:h}
core=${1:A}/core
run=${2:A}
cd "$run"/vn-production-upgrade.*
[[ -s forward/Queued.mp4 && ! -e Queued.mp4 && ! -L Queued.mp4 && ! -e conflict ]]
mkdir conflict conflict/{home,tmp}
cp -pR "backup/VideoNest System 3" conflict/profile
cp -pn forward/Queued.mp4 Queued.mp4
cd conflict
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$run/modules" \
    -I "$core" -L "$core" -lPlayerCore "$tests/Upgrade84Conflict.swift" -o probe
./probe
cmp ../forward/Queued.mp4 ../Queued.mp4
mv ../Queued.mp4 .
