#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Generated two-second PCM fixtures. No microphone or speaker.
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-processing.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,WaveformCache}.swift Sources/VideoNest/NLEAudio*.swift Tests/NLEAudioProcessingChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLEAudioProcessing.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import math
import struct
import wave
for name, channel in {
    "left1000":lambda i:(round(4096*math.sin(math.tau*i/48)),0),
    "right500":lambda i:(0,round(4096*math.sin(math.tau*i/96))),
    "steady":lambda i:(4096,-2048),
    "music":lambda i:(0,4096),
    "voice":lambda i:(4096 if 12000 <= i < 43200 else 0,0),
    "mono":lambda i:(4096,),
    "noise":lambda i:(32,32),
    "high":lambda i:(4096 if i%2 else -4096,0),
    "ramp":lambda i:(i%15001,-(i%8111)),
}.items():
    with wave.open(name+'.wav','wb') as sound:
        pack = struct.Struct('<'+'h'*len(channel(0)))
        sound.setparams((len(channel(0)),2,48000,0,'NONE','uncompressed'))
        sound.writeframes(b''.join(pack.pack(*channel(i)) for i in range(96000)))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
