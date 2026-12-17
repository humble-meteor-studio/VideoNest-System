#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root=${0:A:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-duplicate-review.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
sources=("$root"/Sources/VideoNest/*.swift "$root"/Sources/VideoNest/Camera/*.swift "$root"/Sources/Nest360/*.swift)
# swiftc needs distinct basenames for the implementation and the test entry point.
cp "$root/Tests/DuplicateReview.swift" "$scratch/DuplicateReviewChecks.swift"
xcrun swiftc -j 4 -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "${(@)sources:#*/(VideoNestApp|VideoContextMenu).swift}" "$scratch/DuplicateReviewChecks.swift" -o "$scratch/check"
mkdir "$scratch"/{home,tmp,session}
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
# Relaunch the executable between phases so no task, review cache or decision survives in RAM.
for phase in save resume changed cleared; do
    "$scratch/check" "$phase"
done
