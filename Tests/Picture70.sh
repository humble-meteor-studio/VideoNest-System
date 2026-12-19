#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/Picture70.sh /path/to/ffmpeg [optional prebuilt test module in VN_ENTRY_CORE]
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-picture70.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    core=$scratch
    cp -R "$tests/../Sources" .
    sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
    xcrun swiftc -Onone -j 4 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
        -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
        Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
fi
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore "$tests/Picture70.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=360x200:r=25:d=0.04,loop=loop=24:size=1:start=0,crop=320:180:x='20+10*mod(n,2)':y=10" -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 Shake.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=360x200:r=25:d=0.04,loop=loop=24:size=1:start=0,crop=320:180:x=20:y='4+8*mod(n,2)'" -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 Vertical.mov
shasum -a 256 Shake.mov Vertical.mov > originals.sha256
./check
shasum -a 256 -c originals.sha256
