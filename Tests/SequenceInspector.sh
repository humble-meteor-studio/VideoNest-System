#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Run Tests/SequenceInspector.sh. No media or application launch.
set -euo pipefail
umask 077
cd "${0:A:h:h}"
scratch=$(mktemp -d /private/tmp/vn-inspector.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Operations}.swift Sources/VideoNest/SequenceInspectorModel.swift \
    Tests/SequenceInspectorChecks.swift -o "$scratch/check"
"$scratch/check"
