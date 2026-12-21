#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# -ge 3 && -f "$1/libPlayerCore.dylib" && -d "$2" && ! -e "$3" ]] || exit 2
core=$1:A
fixtures=$2:A
out=$3:A
if [[ -n ${4:-} ]]; then originals=$4:A; fi
tests=$0:A:h
mkdir "$out"
cd "$out"
mkdir home tmp profile modules
cp -X "$fixtures"/*.mp4 .
if [[ -n ${4:-} ]]; then cp -X "$originals"/{Watch,Single}.{mp4,en.vtt,sv.srt} .; fi
shasum -a 256 *.mp4 > before.sha256
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
domain="VN-Watch-Audio-$(uuidgen)"
trap 'defaults delete "$domain" >/dev/null 2>&1 || true' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/WatchAudio67.swift" -o "$domain"
"./$domain"
shasum -a 256 -c before.sha256
