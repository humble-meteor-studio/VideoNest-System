#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-timeline.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Operations,TrackControls,TimelineTools}.swift Tests/NLETimeline51.swift \
    -o "$scratch/check"
"$scratch/check"
