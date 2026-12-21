#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Run Tests/NLERevision.sh in a local development checkout.
set -euo pipefail
umask 077
root=${0:A:h:h}
cd "$root"
scratch=$(mktemp -d /tmp/vn-revision.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Document,RevisionFile}.swift Tests/NLERevisionChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLERevision.sh
xcrun swiftc -O -swift-version 6 -D NLE_REVISION_TEST -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o "$scratch/check"
cd "$scratch"
mkdir home session tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
./check seed
result=0
VN_ABORT_BEFORE_PUBLICATION=1 ./check crash || result=$?
[[ $result == 73 ]]
./check verify
