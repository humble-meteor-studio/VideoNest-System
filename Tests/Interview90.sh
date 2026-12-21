#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 5 && -f "$1/libPlayerCore.dylib" && -f "$2" && -f "$3" && -f "$4" && ! -e "$5" ]] || exit 2
core=$1:A
ref=$2:A
root=$5:A
tests=$0:A:h
mkdir "$root" "$root"/{home,tmp,profile}
cp "$3" "$root/Music.wav"
cp "$4" "$root/Photo.png"
cd "$root"
shasum -a 256 "$ref" Music.wav Photo.png >sources.sha
export HOME=$root/home TMPDIR=$root/tmp/ CFFIXED_USER_HOME=$root/home VIDEONEST_REGRESSION_DIR=$root/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Interview90.swift" -o probe
./probe "$ref"
shasum -a 256 -c sources.sha
