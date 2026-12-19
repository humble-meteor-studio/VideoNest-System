#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/ProjectCreation.sh /absolute/path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && -n "$2" && ! -e "$2" && ! -L "$2" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
mkdir "$out"
scratch=$(mktemp -d /private/tmp/vn-creation.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "${tests:h}/Sources" .
cp "$tests/ProjectCreationChecks.swift" .
mkdir home tmp profile A B modules
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/profile"
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
    sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
    core=$scratch
    xcrun swiftc -Onone -j 4 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
        -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
        Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
fi
shasum -a 256 "$core/libPlayerCore.dylib" > "$out/module.sha256"
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore ProjectCreationChecks.swift -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=2 -f lavfi -i sine=f=220:d=2:r=48000 \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le A/Source.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=240x320:r=30:d=3 \
    -c:v libx264 -preset ultrafast -threads 2 -g 30 -bf 0 B/Source.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=120:d=1 \
    -c:v libx264 -preset ultrafast -threads 2 -g 30 -bf 0 Fast.mov
shasum -a 256 A/Source.mov B/Source.mov Fast.mov > "$out/originals.sha256"
./check | tee "$out/results.log"
shasum -a 256 -c "$out/originals.sha256"
