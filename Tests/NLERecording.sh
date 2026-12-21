#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# No capture device, permission prompt, real microphone, or sound output.
set -euo pipefail
umask 077
tests=${0:A:h}
src=$tests/../Sources/VideoNest
scratch=$(mktemp -d /private/tmp/vn-voice.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,Operations,Recording,Portable,Document,RevisionFile,WaveformCache}.swift
       "$src/Camera/ExportDestination.swift" "$tests/NLERecordingChecks.swift")
shasum -a 256 "${files[@]}" "$tests/NLERecording.sh"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
./check capture
./check reopen
for file in "$tests/../Info.plist" "$@"; do
    message=$(plutil -extract NSMicrophoneUsageDescription raw -o - "$file")
    [[ -n "$message" ]]
    print -r -- "$file  $message"
done
