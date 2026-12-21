#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceText.sh. No media or app launch.
set -euo pipefail
umask 077
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-text.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
src=$root/Sources/VideoNest
cp "$src"/{SequenceText,SequenceAutoCaptions,NLEAudioMixer,NLEModel,Analysis77,Ramp77,StudioMotion77,NLEDocument,NLERevisionFile,Subtitles,CacheStamp}.swift \
    "$src"/Camera/ExportDestination.swift "$root/Tests/SequenceTextChecks.swift" .
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" *.swift -o check
./check seed
./check reopen
