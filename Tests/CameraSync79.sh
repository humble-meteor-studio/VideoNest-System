#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
umask 077
[[ $# == 3 && ! -e "$1" && -x "$2" ]] || exit 2
out=${1:A}
ff=${2:A}
core=${3:A}
tests=${0:A:h}
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
python3 "$tests/CameraSync79.py" seed "$ff"
shasum -a 256 A.mov B.mov B2.mov master.wav longA.wav longB.wav > original.sha256
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/CameraSync79.swift" -o probe
./probe
python3 "$tests/CameraSync79.py" verify "$ff"
shasum -c original.sha256
