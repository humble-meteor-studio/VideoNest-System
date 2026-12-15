#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 0 || ( $# == 1 && "$1" == --benchmark ) ]] || { print -u2 "Usage: $0 [--benchmark]"; exit 2; }
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-review.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 6 -O -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    -D REVIEW_STORAGE_TEST Sources/Nest360/{Camera,Frames,Proxy,Group,Moves,Render}.swift Sources/VideoNest/Camera/{Views,Resume}.swift \
    Sources/VideoNest/{MediaQueue,ReviewStore,ReviewMigration,ReviewProgress}.swift Tests/Camera/PreviewFixture.swift Tests/ReviewStorage.swift -o "$scratch/check"
TMPDIR="$scratch/" VIDEONEST_REGRESSION_DIR="$scratch/session" "$scratch/check" "$@"
