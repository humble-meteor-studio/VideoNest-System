#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-export-queue.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp out
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export VIDEONEST_REGRESSION_DIR="$scratch/home"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=3 \
    -f lavfi -i sine=f=440:r=48000:d=3 -c:v libx264 -threads 2 -g 25 -bf 2 -ac 2 -c:a pcm_s16le source.mov
shasum -a 256 source.mov > before.sha256
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer,Document,RevisionFile,ExportQueue}.swift
       "$src"/Camera/ExportDestination.swift "$tests/NLEExportQueueChecks.swift")
shasum -a 256 "${files[@]}"
xcrun swiftc -Onone -D NLE_QUEUE_TEST -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o check
code=0
VN_QUEUE_CRASH_AT="005 - Scene.mov" ./check crash || code=$?
[[ $code == 91 ]]
list=(out/*.mov)
[[ ${#list} == 5 ]]
stat -f "%i %z %m %N" "${list[@]}" > first
shasum -a 256 "${list[@]}" > five.sha256
mv "out/005 - Scene.mov" original-five
cp original-five "out/005 - Scene.mov"
./check ambiguous
mv "out/005 - Scene.mov" foreign-five
mv original-five "out/005 - Scene.mov"
./check restart
stat -f "%i %z %m %N" "${list[@]}" > after
cmp first after
shasum -a 256 -c five.sha256
list=(out/*.mov)
[[ ${#list} == 20 ]]
for file in "${list[@]}"; do
  "$ff" -nostdin -loglevel error -xerror -i "$file" -map 0:v:0 -map 0:a:0 -f null -
done
echo "PASS crash after publication 5, unchanged first 5, full decode of exactly 20 files"
./check failures
shasum -a 256 -c before.sha256

mkdir mp4job
cp source.mov mp4job/
(cd mp4job && ../check mp4 && "$ff" -nostdin -loglevel error -xerror -i new.mp4 -map 0:v -map 0:a -f null -)
