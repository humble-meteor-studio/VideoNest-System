#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/NLEAudio.sh runs short, silent PCM checks without opening the app.
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-mix.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLEModel.swift Sources/VideoNest/NLEAudio*.swift Sources/VideoNest/SequenceSyncSignal.swift Tests/NLEAudio.swift Tests/Studio9Audio.swift -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import struct
import wave
for name, rate, channels in [('A', 48000, 2), ('B', 48000, 2), ('C', 44100, 1)]:
    with wave.open(name + '.wav', 'wb') as sound:
        sound.setparams((channels, 2, rate, 0, 'NONE', 'uncompressed'))
        sound.writeframes(b''.join(struct.pack('<h', ((i * 13 + c * 47 + ord(name)) % 251 - 125) * 128)
                                   for i in range(rate * 3 if name == 'C' else rate // 2) for c in range(channels)))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
