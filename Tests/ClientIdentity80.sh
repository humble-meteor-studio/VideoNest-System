#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Arguments: fresh output folder, PlayerCore directory, saved 79 analysis79 fixture directory.
set -euo pipefail
umask 077
[[ $# == 3 && ! -e "$1" && -f "$2/libPlayerCore.dylib" && -f "$3/Restart.vnedit" && -f "$3/validated.log" ]] || exit 2
out=${1:A}
core=${2:A}
fixture=${3:A}
tests=${0:A:h}
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
shasum -a 256 "$fixture"/{Restart.vnedit,validated.log} > before.sha256
cp -X "$fixture"/{Restart.vnedit,validated.log} .
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/ClientIdentity80.swift" -o probe
for i in {1..8}; do ./probe; done > runs.log
sort runs.log | uniq -c
[[ $(sort -u runs.log | wc -l) -eq 1 ]]
diff <(cut -d' ' -f2-3 validated.log | sort -u) <(cut -d' ' -f2-3 runs.log | sort -u)
./probe compatibility
shasum -a 256 -c before.sha256
