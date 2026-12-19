#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
here=${0:A:h}
core=${1:A}
previous=${3:-$core}
ffmpeg=${2:A}
scratch=$(mktemp -d /private/tmp/vn-protect.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile 'VideoNest System 7.1 Development'
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
function compileProtection {
  xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" -I "$1" -L "$1" -lPlayerCore "$here/$2.swift" -o "$3"
}
compileProtection "$previous" Protection56 legacy
compileProtection "$core" Protection56 check
"$ffmpeg" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=384x192:r=25:d=1 -c:v libx264 -threads 2 -g 25 clip.mov
cp clip.mov source.mov
VIDEONEST_REGRESSION_DIR="$scratch/VideoNest System 7.1 Development" ./legacy seed
shasum -a 256 clip.mov source.mov old.vnedit >before
find 'VideoNest System 7.1 Development' -type f -exec shasum -a 256 {} + >>before
./check enqueue
./check cold
shasum -a 256 -c before
printf 'broken' > 'profile/Export Queue/ExportQueue.vnqueue'
./check corrupt
compileProtection "$core" DeepVisual56 deep
./deep
