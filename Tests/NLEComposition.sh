#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-composition.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer,Document,RevisionFile}.swift
       "$src/Camera/ExportDestination.swift" "$tests/NLEComposition.swift")
shasum -a 256 "${files[@]}" "$tests/NLEComposition.sh"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=black:s=320x180:r=25:d=1" \
    -vf "drawbox=0:0:160:90:red:fill,drawbox=160:0:160:90:lime:fill,drawbox=0:90:160:90:blue:fill,drawbox=160:90:160:90:white:fill,drawbox=0:0:160:90:yellow:fill:enable='gte(n,8)'" \
    -c:v libx264 -threads 2 -crf 12 -pix_fmt yuv420p -g 25 landscape.mov
"$ff" -nostdin -loglevel error -n -display_rotation:v:0 90 -i landscape.mov -c copy portrait.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=red@0.5:s=320x180,format=rgba" \
    -frames:v 1 -threads 1 overlay.png
shasum -a 256 *.mov *.png > before.sha256
./check
shasum -a 256 -c before.sha256
