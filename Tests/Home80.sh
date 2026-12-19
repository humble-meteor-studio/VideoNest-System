#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -f "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
ff=${1:A}
core=${2:A}
results=${3:A}
tests=${0:A:h}
mkdir -p "$results"
scratch=$(mktemp -d /tmp/vn-home80.XXXXXXXX)
cd "$scratch"
mkdir home profile tmp
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home VIDEONEST_REGRESSION_DIR=$scratch/profile TMPDIR=$scratch/tmp/ NSUnbufferedIO=YES
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/PlaybackHomeChecks.swift > "$results/checks.sha256"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=4 -c:v libx264 -threads 2 -preset ultrafast -g 25 -bf 0 input.mp4
name=vn-home80-$(uuidgen)
{ print '@testable import PlayerCore'; cat "$tests/PlaybackHomeChecks.swift"; } > Probe.swift
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o "$name"
"./$name" "$scratch/input.mp4" "$scratch/files" | tee "$results/home.log"
