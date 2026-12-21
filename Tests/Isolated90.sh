#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && -f "$1/libPlayerCore.dylib" && -f "$2" && ! -e "$3" ]] || exit 2
case "$4" in
    QueueStop90|Check90) ;;
    *) exit 2 ;;
esac
tests=$0:A:h
core=$1:A
ref=$2:A
mkdir "$3"
cd "$3"
mkdir home tmp profile
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/$4.swift" -o probe
./probe "$ref"
