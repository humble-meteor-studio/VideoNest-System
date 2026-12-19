#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
ff=${1:A}
tests=${0:A:h}
core=${VN_ENTRY_CORE:A}
scratch=$(mktemp -d /private/tmp/vn-projects.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp session
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/session"
VN_REPAIR_ONLY=1 "$tests/MakeFormatSamples.sh" "$ff" "$scratch/media"
shasum -a 256 media/interrupted.mp4 > before.sha256
{ print '@testable import PlayerCore'; cat "$tests/ProjectIsolation.swift"; } > Probe.swift
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore Probe.swift -o check
./check "${@:2}"
shasum -a 256 -c before.sha256
