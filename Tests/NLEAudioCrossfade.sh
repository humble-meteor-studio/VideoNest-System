#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-crossfade.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,WaveformCache}.swift Sources/VideoNest/NLEAudio*.swift Tests/NLEAudioCrossfadeChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLEAudioCrossfade.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import struct
import wave
for name in ['out','in']:
    with wave.open(name+'.wav','wb') as sound:
        sound.setparams((1,2,48000,0,'NONE','uncompressed'))
        sound.writeframes(b''.join(struct.pack('<h', -4096 if name == 'in' else
                                8192 if i < 12000 else 4096) for i in range(48000)))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
