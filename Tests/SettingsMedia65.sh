#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -f "$1/libPlayerCore.dylib" && ! -e "$2" ]] || exit 2
tests=$0:A:h
core=$1:A
mkdir "$2"
cd "$2"
mkdir home tmp profile
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
# cfprefsd can share a command-line executable's preferences across HOME directories.
domain="VideoNestSettingsMedia65-$(uuidgen)"
trap 'defaults delete "$domain" >/dev/null 2>&1 || true' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/SettingsMedia65.swift" -o "$domain"
"./$domain"
