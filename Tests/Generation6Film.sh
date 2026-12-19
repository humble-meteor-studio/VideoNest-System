#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/Generation6Film.sh /absolute/path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
mkdir "$out"
scratch=$(mktemp -d /private/tmp/vn-film.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
cp -R "$tests/../Sources" .
mkdir home tmp profile split modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
find Sources -type f -print0 | xargs -0 shasum -a 256 | sort > "$out/source.sha256"
shasum -a 256 "$tests"/Generation6{Film.sh,Film.swift,Media.py} > "$out/probe.sha256"
sed -i '' '/^@main$/d' Sources/VideoNest/VideoNestApp.swift
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules")
xcrun swiftc -O -j 5 "${flags[@]}" -module-name PlayerCore -enable-testing -emit-library -emit-module \
    -emit-module-path PlayerCore.swiftmodule Sources/VideoNest/*.swift Sources/VideoNest/Camera/*.swift \
    Sources/Nest360/*.swift -o "$scratch/libPlayerCore.dylib"
xcrun swiftc "${flags[@]}" -I . -L . -lPlayerCore "$tests/Generation6Film.swift" -o check
python3 "$tests/Generation6Media.py" "$ff" generate
shasum -a 256 A/Lake.mov B/Lake.mov C/Pier.mov air.wav music.wav > "$out/originals.sha256"
./check | tee "$out/film.log"
python3 "$tests/Generation6Media.py" "$ff" verify | tee "$out/media.log"
shasum -a 256 -c "$out/originals.sha256"
(cd "${tests:h}"; shasum -a 256 -c "$out/source.sha256") > "$out/recheck.log"
