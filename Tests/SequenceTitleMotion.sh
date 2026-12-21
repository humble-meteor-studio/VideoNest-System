#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
root=$0:A:h:h
scratch=$(mktemp -d /private/tmp/vn-title-motion.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
src="$root/Sources/VideoNest"
cp "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Operations,Document,RevisionFile,Import,AudioMixer,Picture,ExportJob,Writer}.swift \
    "$src"/Camera/ExportDestination.swift "$root/Tests/SequenceTitleMotion.swift" .
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" *.swift -o check
./check seed
./check reopen
