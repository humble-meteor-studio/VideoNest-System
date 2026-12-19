#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/Selective81.sh. Optional VN_ENTRY_CORE points to a prebuilt test module.
set -euo pipefail
umask 077
tests=${0:A:h}
scratch=$(mktemp -d /private/tmp/vn-selective81.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
if [[ -n ${VN_ENTRY_CORE:-} ]]; then
    core=${VN_ENTRY_CORE:A}
else
    core=$scratch
    cp -R "$tests/../Sources" .
    sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
    xcrun swiftc -Onone -j 4 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
        -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
        Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
fi
xcrun swiftc "${flags[@]}" -I "$core" -L "$core" -lPlayerCore "$tests/Selective81.swift" -o check
./check
