#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/ProjectSetup.sh /absolute/path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn-project.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "${tests:h}/Sources" .
mkdir home tmp profile A B modules
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/profile"
find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    core=$scratch
    xcrun swiftc -Onone -j 4 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
    -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
    Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
fi
check="vn-setup-$(uuidgen)"
sheet="vn-sheet-$(uuidgen)"
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore "$tests/ProjectSetupChecks.swift" -o "$check"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=2 -f lavfi -i sine=f=220:d=2:r=48000 \
    -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le A/Source.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=30:d=3 \
    -c:v libx264 -preset ultrafast -threads 2 -g 30 -bf 0 B/Source.mov
shasum -a 256 A/Source.mov B/Source.mov > "$out/originals.sha256"
"./$check" | tee "$out/results.log"
shasum -a 256 -c "$out/originals.sha256"
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore "$tests/ProjectSheet.swift" -o "$sheet"
mkdir sheet-home sheet-profile
CFFIXED_USER_HOME="$scratch/sheet-home" HOME="$scratch/sheet-home" VIDEONEST_REGRESSION_DIR="$scratch/sheet-profile" "./$sheet" | tee "$out/sheet.log"
