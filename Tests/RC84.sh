#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -f "$1/libPlayerCore.dylib" && ! -e "$2" ]] || exit 2
core=${1:A}
tests=${0:A:h}
mkdir "$2"
cd "$2"
mkdir home tmp profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/RC84.swift" -o check
HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile ./check "$tests/../Info.plist"
