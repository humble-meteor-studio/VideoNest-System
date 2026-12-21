#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceColor.sh. Synthetic 3D color cubes, no app launch.
set -euo pipefail
umask 077
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-color.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp "$root"/Sources/VideoNest/{NLEModel,Analysis77,Ramp77,StudioMotion77,SequenceColorCube}.swift "$root"/Tests/SequenceColorChecks.swift .
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" *.swift -o check
./check
