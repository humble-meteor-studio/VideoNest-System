#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=$0:A:h
src=$tests/../Sources/VideoNest
ff=$1:A
scratch=$(mktemp -d /private/tmp/vn-proxy.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp cache
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
cp "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer,ProxyWriter,ProxyCache}.swift \
    "$src"/Camera/ExportDestination.swift "$tests/SequenceProxyChecks.swift" .
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" *.swift -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=1280x720:r=25:d=1.2 \
    -vf "select='not(eq(mod(n,5),1))'" -fps_mode vfr -c:v libx264 -threads 2 -g 12 -bf 2 landscape.mov
"$ff" -nostdin -loglevel error -n -display_rotation:v:0 90 -i landscape.mov -c copy portrait.mov
echo 'private recording' > cache/voice.m4a
echo 'Åäö' > cache/edited.srt
echo 'project' > cache/work.vnedit
shasum -a 256 portrait.mov cache/{voice.m4a,edited.srt,work.vnedit} > before.sha256
./check
shasum -a 256 -c before.sha256
