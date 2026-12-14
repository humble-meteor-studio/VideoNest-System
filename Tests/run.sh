#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-local.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{SystemInspector,CacheStamp,MediaInfo,Subtitles}.swift Tests/LocalFiles.swift -o "$scratch/local"
"$scratch/local"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{MPEG1AVI,AVIContainer,AVIMovieLayout}.swift Tests/LegacyContainers.swift -o "$scratch/containers"
"$scratch/containers"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{SystemInspector,CacheStamp,MediaInfo}.swift Tests/MPEGStreams.swift -o "$scratch/mpeg"
"$scratch/mpeg"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/SystemRemux.swift Tests/Matroska.swift -o "$scratch/matroska"
"$scratch/matroska"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{CacheStamp,SkipReadAhead}.swift Tests/ReadAheadChecks.swift -o "$scratch/hints"
"$scratch/hints"
