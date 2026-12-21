#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -f "$1" && -e "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
film=$1:A
core=$2:A
out=$3:A
tests=$0:A:h
mkdir "$out"
cd "$out"
mkdir home tmp profile
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
args=()
if ! [[ -e "$core/../Sources/VideoNest/StudioSkips.swift" ]]; then
    # Link just the extension when exercising this change on the earlier shared core.
    echo '@testable import PlayerCore' > StudioSkips.swift
    cat "$tests/../Sources/VideoNest/StudioSkips.swift" >> StudioSkips.swift
    args+=(StudioSkips.swift)
fi
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
   -I "$core" -L "$core" -lPlayerCore "$tests/StudioSkips90.swift" "${args[@]}" -o skipProof
for step in skip reopen reset; do ./skipProof "$film" "$step"; done
