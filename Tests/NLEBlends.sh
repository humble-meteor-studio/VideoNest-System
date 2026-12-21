#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-blends.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,SubjectTracker78,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Operations,Import,AudioMixer,Picture,ExportJob,Writer}.swift "$src/StillMotion.swift"
       "$src/Camera/ExportDestination.swift" "$tests/NLEBlends.swift")
shasum -a 256 "${files[@]}" "$tests/NLEBlends.sh"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=black:s=320x180:r=25:d=1" \
    -vf "drawbox=0:0:160:180:red:fill:enable='gte(n,10)',drawbox=0:0:160:180:lime:fill:enable='gte(n,14)',drawbox=160:0:160:180:yellow:fill" \
    -c:v libx264 -threads 2 -crf 12 -pix_fmt yuv420p -g 25 outgoing.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=blue:s=320x180:r=25:d=1" \
    -vf "drawbox=160:0:160:180:cyan:fill" -c:v libx264 -threads 2 -crf 12 -pix_fmt yuv420p -g 25 incoming.mov
shasum -a 256 *.mov > before.sha256
./check
shasum -a 256 -c before.sha256
