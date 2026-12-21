#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -e "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
core=${2:A}
mkdir "$3"
cd "$3"
mkdir home tmp profile
export HOME=$PWD/home CFFIXED_USER_HOME=$PWD/home TMPDIR=$PWD/tmp/ VIDEONEST_REGRESSION_DIR=$PWD/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
    -I "$core" -L "$core" -lPlayerCore "$tests/Creative77.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i 'testsrc2=s=640x360:r=25:d=0.8' \
    -c:v prores_ks -profile:v 2 -threads 2 -pix_fmt yuv422p10le -colorspace bt709 -color_trc bt709 -color_primaries bt709 charts.mov
shasum -a 256 charts.mov > originals
./check
shasum -a 256 -c originals
