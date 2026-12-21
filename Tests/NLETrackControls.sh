#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# No sound device or application window is used.
set -euo pipefail
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-multitrack.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Import,AudioMixer,Operations,TrackControls}.swift Tests/NLETrackControlsChecks.swift)
shasum -a 256 "${files[@]}" Tests/NLETrackControls.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
python3 - <<'PY'
import struct
import wave
for freq in (440, 660):
    with wave.open(str(freq) + '.wav', 'wb') as sound:
        sound.setparams((2, 2, 48000, 0, 'NONE', 'uncompressed'))
        sound.writeframes(b''.join(struct.pack('<hh', a, -a//2) for i in range(24000)
                                   for a in [8192 if (i * freq * 2 // 48000) % 2 == 0 else -8192]))
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
