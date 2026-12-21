#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Pass a full ffmpeg with drawtext for the optional numbered-picture checks.
set -euo pipefail
umask 077
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-shot.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{A,B,home}
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    Sources/VideoNest/{NLEModel,Analysis77,Ramp77,StudioMotion77,NLEOperations,NLEShot,NLEImport,SourceMonitor}.swift Tests/NLEShotChecks.swift -o "$scratch/check"
if (( $# == 0 )); then "$scratch/check"; exit; fi
ff=${1:A}
cd "$scratch"
for folder in A B; do
    offset=0
    [[ "$folder" = B ]] && offset=100
    "$ff" -nostdin -loglevel error -n -f lavfi -i "color=s=160x90:r=25:d=2" \
      -vf "geq=lum='16+219*mod(floor((N+$offset)/pow(2,floor(X/20))),2)':cb=128:cr=128,drawtext=fontfile=/System/Library/Fonts/Monaco.ttf:text='$folder%{n}':fontsize=24:x=45:y=30:box=1:boxcolor=black:fontcolor=white" \
      -an -c:v libx264 -threads 2 -bf 2 -g 12 -crf 12 -pix_fmt yuv420p "$folder/take.mov"
done
# Let macOS finish recording provenance on the two freshly created test
# movies before the import checks their identity (including ctime).
sleep 1
shasum -a 256 {A,B}/take.mov > before.sha256
./check "$scratch/A/take.mov" "$scratch/B/take.mov"
shasum -a 256 -c before.sha256
