#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -f "$1/libPlayerCore.dylib" && -f "$2" && ! -e "$3" ]] || exit 2
core=$1:A
out=$3:A
tests=$0:A:h
mkdir "$out"
root=$(mktemp -d "$out/vn-screen.XXXXXXXX")
mkdir "$root"/{home,tmp,session,clips}
cp -X "$2" "$root/clips/A.mp4"
cd "$root"
export HOME=$root/home TMPDIR=$root/tmp/ CFFIXED_USER_HOME=$root/home VIDEONEST_REGRESSION_DIR=$root/session VN_DISPLAY_RUN=$root NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Focus90.swift" -o probe
./probe
