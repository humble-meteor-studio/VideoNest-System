#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -s "$1/core/libPlayerCore.dylib" && -x "$2" && ! -e "$3" ]] || exit 2
tests=${0:A:h}
core=${1:A}/core
ff=${2:A}
mkdir -p "$3"
cd "$3"
mkdir home tmp profile modules
export HOME=$PWD/home TMPDIR=$PWD/tmp/ CFFIXED_USER_HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile NSUnbufferedIO=YES
# Extend the existing checks through 83, covering production and development.
# Keep the preference entirely in the process's argument domain.
sed -e 's/"VideoNest 10.1 Development 78"\]/"VideoNest 10.1 Development 78"] + (79...83).map { "VideoNest 10.2 Development " + String($0) }/' \
    -e 's/folder.appending(path:history\[2\])/folder.appending(path:"VideoNest 10.2 Development 84")/' \
    -e 's/index < 2 ? \[live,dev\] : \[live\]/[live,dev]/' \
    -e 's/d.set(\[String\](),forKey:SequenceDependencies.foldersKey)/func choose(_ value: Bool?) { var domain: [String: Any] = [SequenceDependencies.foldersKey: [String]()]; domain[SequenceDependencies.legacyKey] = value; d.removeVolatileDomain(forName: UserDefaults.argumentDomain); d.setVolatileDomain(domain, forName: UserDefaults.argumentDomain) }/' \
    -e 's/d.removeObject(forKey:key)/choose(nil)/g' -e 's/d.set(false,forKey:key)/choose(false)/g' -e 's/d.set(true,forKey:key)/choose(true)/g' \
    -e '/let key = SequenceDependencies.legacyKey/d' "$tests/Protection78.swift" > Protection.swift
grep -q '79...83' Protection.swift
! grep -q 'd.set(' Protection.swift
probe="VNUpgrade84-$(uuidgen)"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$PWD/modules" \
    -I "$core" -L "$core" -lPlayerCore Protection.swift -o "$probe"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x192:r=25:d=1 -c:v libx264 -preset ultrafast -threads 2 -g 25 follow.mov
shasum -a 256 "$core/libPlayerCore.dylib" "$tests"/{Upgrade84Protection.sh,Protection78.swift} Protection.swift > inputs.sha256
"./$probe" | tee results.log
[[ $(grep -c 'consent on/off' results.log) == 16 ]]
print "PASS 16 profile pairs, unknown names ignored, linked profiles blocked, prior data preserved"
