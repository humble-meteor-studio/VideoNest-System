#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
root=${0:A:h:h}
cd "$root"
scratch=$(mktemp -d /private/tmp/vn-tools.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Operations,AdvancedOperations}.swift Tests/NLEAdvancedChecks.swift -o "$scratch/check"
"$scratch/check"
