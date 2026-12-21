#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && -f $1/libPlayerCore.dylib && -f $2/libPlayerCore.dylib && -d $3 && ! -e $4 ]] || exit 2
tests=${0:A:h}
ref=${1:A}
current=${2:A}
clips=${3:A}
result=${4:A}
mkdir "$result"
# Keep one file order and one route, run serially and reject route changes.
for label in ref current; do
    flags=()
    if [[ $label == current ]]; then flags=(-D WATCH80); fi
    module=${(P)label}
    out=$result/$label
    mkdir -p "$out"/{home,tmp,profile}
    xcrun swiftc -parse-as-library "${flags[@]}" -swift-version 6 -target arm64-apple-macosx27.0 \
        -module-cache-path "$result/modules" -I "$module" -L "$module" -lPlayerCore \
        "$tests/WatchSwitch80.swift" -o "$out/check"
done
for label in ref current; do
    out=$result/$label
    HOME=$out/home CFFIXED_USER_HOME=$out/home TMPDIR=$out/tmp/ VIDEONEST_REGRESSION_DIR=$out/profile \
        BACK=1 NSUnbufferedIO=YES "$out/check" "$clips" | tee "$out/log"
done
python3 "$tests/CompareWatch80.py" "$result" | tee "$result/summary.txt"
