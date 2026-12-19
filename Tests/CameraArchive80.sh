#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -f "$1/libPlayerCore.dylib" && ! -e "$2" ]] || exit 2
core=${1:A}
results=${2:A}
tests=${0:A:h}
mkdir -p "$results"
scratch=$(mktemp -d /tmp/vn-camera80.XXXXXXXX)
cd "$scratch"
mkdir home tmp profile
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/{CameraQueue.swift,CameraArchive80.sh} > "$results/checks.sha256"
{ print '@testable import PlayerCore'; cat "$tests/CameraQueue.swift"; } > Probe.swift
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home VIDEONEST_REGRESSION_DIR=$scratch/profile TMPDIR=$scratch/tmp/ NSUnbufferedIO=YES ./check | tee "$results/CameraQueue.log"
