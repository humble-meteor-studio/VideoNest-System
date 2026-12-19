#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SetupLayout.sh /absolute/path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn-layout.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/profile"
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    core=$scratch
    cp -R "$tests/../Sources" .
    find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
    sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
    xcrun swiftc -Onone -j 4 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
        -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
        Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
fi
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore "$tests/SetupLayout.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=25:d=2 \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 Roxen_001.mov
shasum -a 256 Roxen_001.mov > "$out/original.sha256"
./check "$out" | tee "$out/results.log"
shasum -a 256 -c "$out/original.sha256"
