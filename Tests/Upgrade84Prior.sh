#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && ! -e "$2" ]] || exit 2
old=${1:A}
out=${2:A}
[[ $(plutil -extract CFBundleVersion raw "$old/Info.plist") == 61 &&
   $(plutil -extract CFBundleShortVersionString raw "$old/Info.plist") == 8.1.1 ]] || exit 2
mkdir -p "$out/input/Tests"
cp "${0:A:h}/Core80.sh" "$out/input/Tests/"
cp "$old/Info.plist" "$out/input/"
cd "$old"
# Some expanded source copies contain duplicate Finder files. Never omit a distinct file.
for f in Sources/**/*.swift; do
    if [[ "$f" == *' 2.swift' ]]; then
        cmp "$f" "${f% 2.swift}.swift"
        print "$f" >> "$out/duplicates.log"
    else
        mkdir -p "$out/input/${f:h}"
        cp "$f" "$out/input/$f"
    fi
done
exec /bin/zsh -f "$out/input/Tests/Core80.sh" "$out/core61"
