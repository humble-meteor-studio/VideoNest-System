#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && ! -e "$1" ]] || exit 2
out=$1:A
core=$2:A
base=$0:A:h
mkdir -p "$out"/{home,profile,tmp}
cd "$out"
export CFFIXED_USER_HOME=$PWD/home HOME=$PWD/home TMPDIR=$PWD/tmp/ VIDEONEST_REGRESSION_DIR=$PWD/profile
export DYLD_LIBRARY_PATH=$core
python3 - <<'PY'
import wave,struct
with wave.open('Stereo.wav','wb') as sound:
    sound.setparams((2,2,48000,0,'NONE',''))
    sound.writeframes(b''.join(struct.pack('<hh',8192 if i%240<120 else -8192,4096 if i%120<60 else -4096) for i in range(48000)))
PY
shasum -a 256 Stereo.wav > original.sha256
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$base/Exchange78.swift" -o test
./test
shasum -a 256 -c original.sha256
file Audio/Timeline.aaf
python3 "$base/Exchange78.py"
