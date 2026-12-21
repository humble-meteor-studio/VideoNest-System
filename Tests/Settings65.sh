#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -f "$1/libPlayerCore.dylib" && ! -e "$2" ]] || exit 2
core=$1:A
out=$2:A
tests=$0:A:h
mkdir "$out"
cd "$out"
mkdir home tmp profile
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
# cfprefsd can share a command-line executable's preferences across HOME directories.
domain="VideoNestSettings65-$(uuidgen)"
trap 'defaults delete "$domain" >/dev/null 2>&1 || true' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
   -I "$core" -L "$core" -lPlayerCore "$tests/Settings65.swift" -o "$domain"
"./$domain" "$tests/../Manual"
