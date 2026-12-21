#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-speed.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,WaveformCache}.swift Sources/VideoNest/NLEAudio*.swift Tests/NLEAudioSpeedChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLEAudioSpeed.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import math
import struct
import wave
for name in ['tone', 'pulse']:
    with wave.open(name+'.wav','wb') as sound:
        sound.setparams((2,2,48000,0,'NONE','uncompressed'))
        def source(i):
            x = round(10000*math.sin(2*math.pi*440*i/48000))
            if name == 'pulse': x = 12000 if i%48000 < 1200 else 0
            return struct.pack('<hh',x,-x)
        sound.writeframes(b''.join(source(i) for i in range(192000)))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
