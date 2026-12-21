#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -f "$1" && -e "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
portrait=$1:A
core=$2:A
out=$3:A
tests=$0:A:h
mkdir "$out"
cd "$out"
mkdir home tmp profile
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
cp "$portrait" Portrait.mp4
shasum -a 256 Portrait.mp4 > sources.sha
args=()
if [[ "${VN_COMPARISON_ONLY:-}" == 1 ]] && ! cmp -s "$tests/../Sources/VideoNest/StudioDeliverySet.swift" "$core/../Sources/VideoNest/StudioDeliverySet.swift"; then
    # Reuse the shared core for a text-only change in the standalone view.
    echo '@testable import PlayerCore' > StudioDeliverySet.swift
    cat "$tests/../Sources/VideoNest/StudioDeliverySet.swift" >> StudioDeliverySet.swift
    args+=(StudioDeliverySet.swift)
fi
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
   -I "$core" -L "$core" -lPlayerCore "$tests/StudioProgress64.swift" "${args[@]}" -o progress
./progress
shasum -a 256 -c sources.sha
