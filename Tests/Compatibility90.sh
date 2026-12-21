#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && -f "$1/libPlayerCore.dylib" && -f "$2/libPlayerCore.dylib" && -f "$3/Studio.vnedit" && ! -e "$4" ]] || exit 2
old=$1:A
new=$2:A
film=$3:A
tests=$0:A:h
mkdir "$4" "$4"/{home,tmp,profile}
cd "$4"
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
shasum -a 256 "$film"/*.vnedit > documents.sha
for core in "$old" "$new"; do
  flags=()
  if [[ "$core" == "$old" ]]; then flags=(-D READER61); fi
  xcrun swiftc "${flags[@]}" -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Compatibility90.swift" -o probe
  ./probe "$film/Legacy.vnedit" "$film/Studio.vnedit"
done
shasum -a 256 -c documents.sha
