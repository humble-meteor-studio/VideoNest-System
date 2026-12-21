#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests/SequenceAudioTracks.sh /path/to/ffmpeg. No speaker or microphone.
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-audio-choice.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{Analysis77,Ramp77,StudioMotion77}.swift Sources/VideoNest/NLE{Model,Import,AudioMixer,WaveformCache,TrackControls,Operations,Picture,ExportJob,Writer}.swift
       Sources/VideoNest/Camera/ExportDestination.swift Sources/VideoNest/Sequence{AudioTracks,InspectorModel}.swift
       Tests/SequenceAudioTracksChecks.swift)
shasum -a 256 "${files[@]}" Tests/SequenceAudioTracks.sh
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 "${files[@]}" -o "$scratch/check"
cd "$scratch"
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=1 \
    -f lavfi -i sine=f=440:r=48000:d=1 -f lavfi -i 'sine=f=880:r=48000:d=1,volume=0.25' \
    -map 0:v -map 1:a -map 2:a -metadata:s:a:0 language=eng -metadata:s:a:1 language=spa \
    -c:v libx264 -threads 2 -preset ultrafast -g 25 -bf 0 -ac 2 -c:a pcm_s16le source.mov
"$ff" -nostdin -loglevel error -n -i source.mov -map 0:v -map 0:a:0 -c copy single.mov
shasum -a 256 source.mov single.mov > original
./check
shasum -a 256 -c original
for n in 0 1; do
    "$ff" -nostdin -loglevel error -n -i source.mov -map 0:a:$n -ac 2 -f f32le "track$n.raw"
done
"$ff" -nostdin -loglevel error -n -i result.mov -map 0:a:0 -ac 2 -f f32le result.raw
python3 - <<'PY'
import array
import pathlib
def read(name):
    pcm = array.array('f', pathlib.Path(name + '.raw').read_bytes())
    assert len(pcm) == 96000, (name, len(pcm))
    return pcm
a,b,preview,export = map(read, ['track0','track1','preview','result'])
assert max(a) > 3 * max(b) > 0
left, right = 19200*2, 38400*2
reference = list(a[:left]) + [s*0.5 for s in b[left:right]] + [0.0]*(96000-right)
for name, actual in [('preview',preview), ('export',export)]:
    error = max(abs(x-y) for x,y in zip(actual,reference))
    assert error <= 1e-6, (name,error)
    print('PASS', name, len(actual), 'PCM values, max error',error)
assert preview == export
print('PASS independent 440/880 Hz source references, selected track, gain, frozen silence, transition boundaries')
PY
