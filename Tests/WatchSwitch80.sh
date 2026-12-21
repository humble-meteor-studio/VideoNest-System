#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
flags=()
[[ ${WATCH80:-0} == 1 ]] && flags+=(-D WATCH80)
umask 077
base=${0:A:h:h}
cd "$base"
out="$base/outputs/$1"
core=${2:A}
[[ ! -e "$out" ]] || exit 2
mkdir -p "$out"/{home,tmp,profile}
xcrun swiftc "${flags[@]}" -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$base/outputs/modules" -I "$core" -L "$core" -lPlayerCore Tests/WatchSwitch80.swift -o "$out/check"
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
"$out/check" "$base/outputs/${3:-media}" | tee "$out/log"
