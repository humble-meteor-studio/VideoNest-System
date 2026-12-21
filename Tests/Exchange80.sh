#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && ! -e "$1" && -x "$2" && -f "$4/Restart.vnedit" ]] || exit 2
out=${1:A}
ff=${2:A}
core=${3:A}
source=${4:A}
tests=${0:A:h}
mkdir -p "$out"/{home,tmp,profile}
cd "$out"
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
cp -X "$source"/{A.mov,B.mov,B2.mov,master.wav,Restart.vnedit} .
shasum -a 256 A.mov B.mov B2.mov master.wav Restart.vnedit > original.sha256
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Exchange80.swift" -o probe
./probe
for format in otio fcpxml; do
    (cd "$format"; cp -X ../master.wav .; python3 "$tests/CameraSync79.py" verify "$ff")
done
shasum -c original.sha256
python3 - "$ff" <<'PY'
import array, subprocess, sys
pcm = array.array('f', subprocess.check_output([sys.argv[1], '-v', 'error', '-i', 'Voice/Segment-0001.mov',
    '-vn', '-ac', '1', '-ar', '48000', '-f', 'f32le', '-']))
assert len(pcm)==48000 and max(map(abs, pcm[:9600])) == 0 and max(map(abs, pcm[9600:])) > 0.1
print("PASS offset rendered into 48000 samples with 9600 samples of leading silence")
PY
