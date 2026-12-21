#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Run Tests/NLEModel.sh. Uses only synthetic timing data, no media or UI.
set -euo pipefail
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-model.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$root"
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Operations}.swift Tests/NLEModelChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLEModel.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${files[@]}" -o "$scratch/check"
"$scratch/check"
