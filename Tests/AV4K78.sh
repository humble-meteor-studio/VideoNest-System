#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && -x "$2" && -e "$3/libPlayerCore.dylib" ]] || exit 2
out=$1:A
ff=$2:A
core=$3:A
tests=${0:A:h}
[[ $4 != seed || ! -e "$out" ]] || exit 2
mkdir -p "$out";cd "$out"
mkdir -p home tmp profile
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
if [[ $4 == seed ]]; then
    python3 "$tests/AV4K78.py" seed "$ff"
    shasum -a 256 {A,B,C}.mov master.wav > original.sha256
    exit 0
fi
if [[ $4 == proxy ]]; then
    touch {A,B,C}.ready
    name=AV4KProxy78
elif [[ $4 == stage ]]; then
    name=AV4KProxy78
elif [[ $4 == live || $4 == export ]]; then
    name=AV4K78
else
    exit 2
fi
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/$name.swift" -o "$name"
"./$name" "$4"
if [[ $4 == export ]]; then
    python3 "$tests/AV4K78.py" verify "$ff"
    shasum -a 256 -c original.sha256
fi
