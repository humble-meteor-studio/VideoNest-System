#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# -ge 1 && $# -le 2 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
fixture=""
if [[ $# == 2 ]]; then
    [[ -n "$2" && ! -e "$2" && ! -L "$2" ]] || exit 2
    fixture=${2:a}
fi
scratch=$(mktemp -d /private/tmp/vn-portable.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp originals away
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,RevisionFile,Document,Portable}.swift "$tests"/NLEPortableChecks.swift)
shasum -a 256 "${files[@]}" "$tests/NLEPortable.sh"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=2 \
    -f lavfi -i anullsrc=r=48000:cl=stereo:d=2 -c:v libx264 -threads 2 -g 25 -bf 2 \
    -c:a pcm_s16le "originals/Film å #1.mov"
cp "originals/Film å #1.mov" originals/proxy.mov
shasum -a 256 originals/*.mov > originals.sha256
./check collect "$fixture"
shasum -a 256 -c originals.sha256
rm -r originals
mv Collected "away/New Place"
cd away
../check open
