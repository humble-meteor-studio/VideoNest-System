#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
ff=${1:A}
cd "${0:A:h:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-endian.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
files=(Sources/VideoNest/{NLEModel,Analysis77,Ramp77,StudioMotion77,NLEImport,NLEAudioMixer,NLEWaveformCache,DuplicateFingerprintAudio,SceneAnalysis,ClipExport*,CacheStamp,Camera/ExportDestination}.swift Tests/AudioEndian60.swift)
shasum -a256 "${files[@]}" Tests/AudioEndian60.sh
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" "${files[@]}" -o "$scratch/check"
cd "$scratch"
function generate { "$ff" -nostdin -loglevel error -n "$@"; }
for spec in 22050:1 48000:2; do
    rate=${spec%:*}
    channels=${spec#*:}
    generate -f lavfi -i "sine=f=512:r=$rate:d=2" -af "volume=0:enable='between(t,0.5,1.3)',volume=0.25:enable='gt(t,1.3)'" \
        -ac "$channels" -c:a pcm_s16le "$rate.wav"
    generate -i "$rate.wav" -c:a pcm_s16be "$rate.aiff"
done
generate -f lavfi -i "color=black:s=128x72:r=25:d=2" -i 22050.aiff -c:v libx264 -preset ultrafast -c:a copy tone.mov
shasum -a256 *.aiff *.wav tone.mov > originals
./check
shasum -a256 -c originals
