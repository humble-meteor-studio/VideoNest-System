#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-audio64.XXXXXXXX")
trap 'rm -r -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Operations,AdvancedOperations}.swift Sources/VideoNest/NLEAudio*.swift Tests/Audio64.swift)
shasum -a 256 "${files[@]}" Tests/audio-review.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import math, struct, wave
with wave.open('input.wav', 'wb') as f:
    f.setparams((2,2,48000,0,'NONE','uncompressed'))
    f.writeframes(b''.join(struct.pack('<hh',0,round(8192*math.sin(2*math.pi*i/48))) for i in range(48000*5)))
with wave.open('impulse.wav', 'wb') as f:
    f.setparams((2,2,48000,0,'NONE','uncompressed'))
    f.writeframes(struct.pack('<hh',8192,0) + bytes(4*4799))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
