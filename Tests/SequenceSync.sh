#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceSync.sh. Silent, isolated waveform and editing checks.
set -euo pipefail
umask 077
root=${0:A:h:h}
scratch=$(mktemp -d /private/tmp/vn-sync.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
src=$root/Sources/VideoNest
cp "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Operations,Document,RevisionFile,Import}.swift "$src"/NLEAudio*.swift \
    "$src"/SequenceSync{,Signal}.swift "$root/Tests/SequenceSyncChecks.swift" .
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    *.swift -o check
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
python3 - <<'PY'
import math, random, struct, wave
random.seed(78454)
rate=48000
def write(name, samples):
    with wave.open(name+'.wav', 'wb') as sound:
        sound.setparams((1,2,rate,0,'NONE','uncompressed'))
        sound.writeframes(b''.join(struct.pack('<h', int(s)) for s in samples))
signal=[]
while len(signal)<rate*4:
    level=random.randint(0,20000)
    signal.extend(random.uniform(-level,level) for _ in range(random.randint(500,6000)))
signal=signal[:rate*4]
write('camera',signal)
write('padded',[0]*10591+signal)
write('short',signal[14583:-13000])
write('quiet',[0]*rate)
PY
shasum -a 256 *.wav > originals
./check
shasum -a 256 -c originals
