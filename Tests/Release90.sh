#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# -ge 3 && -f "$1/libPlayerCore.dylib" && -f "$2" && ! -e "$3" ]] || exit 2
core=${1:A}
movie=${2:A}
results=${3:A}
tests=${0:A:h}
mkdir "$results"
cd "$results"
mkdir profile home tmp
export HOME=$PWD/home TMPDIR=$PWD/tmp/ VIDEONEST_REGRESSION_DIR=$PWD/profile
export CFFIXED_USER_HOME=$HOME
cp "$movie" A.mov
cp "$movie" B.mov
shasum -a 256 A.mov B.mov > sources.sha
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Release90.swift" -o probe
./probe
shasum -a 256 -c sources.sha
