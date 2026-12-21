#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -f "$1/libPlayerCore.dylib" && -d "$2/camera" && ! -e "$3" ]] || exit 2
tests=$0:A:h
core=$1:A
media=$2:A
mkdir "$3"
cd "$3"
mkdir home tmp profile
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Production64.swift" -o probe
./probe "$media" "$tests/../Sources/Nest360/Sphere.metal"
