#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && ! -e "$1" ]] || exit 2
out=$1:A
core=$2:A
ffmpeg=$3:A
base=$0:A:h
mkdir -p "$out"/{home,profile}
cd "$out"
export CFFIXED_USER_HOME=$PWD/home HOME=$PWD/home VIDEONEST_REGRESSION_DIR=$PWD/profile
export DYLD_LIBRARY_PATH=$core
"$ffmpeg" -loglevel error -nostdin -f lavfi -i testsrc2=s=320x180:r=30000/1001 -f lavfi -i sine=sample_rate=48000 -t 2 -c:v mpeg4 -c:a pcm_s16le 'Räven & #1.mov'
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$out/modules" -I "$core" -L "$core" -lPlayerCore "$base/Exchange77.swift" -o test
if [[ -n ${VN_OTIO_READER:-} ]]; then
    PYTHONPATH=$VN_OTIO_READER python3 - <<'PYTHON'
import opentimelineio as otio
tm = lambda value: otio.opentime.RationalTime(value, 24000/1001)
span = lambda start, length: otio.opentime.TimeRange(tm(start),tm(length))
t = otio.schema.Timeline(name="Independent", global_start_time=tm(0))
for kind in ["Video","Audio"]:
    track = otio.schema.Track(name=kind,kind=kind)
    track.append(otio.schema.Gap(source_range=span(0,3)))
    ref = otio.schema.ExternalReference(target_url="file:///absent/source.mov",available_range=span(55,40))
    track.append(otio.schema.Clip(name="Cut",media_reference=ref,source_range=span(60,12)))
    t.tracks.append(track)
otio.adapters.write_to_file(t,"external.otio")
PYTHON
fi
./test
"$ffmpeg" -v error -xerror -i cuts.reference.mov -map 0:v -map 0:a -f null -
python3 "$base/Exchange77Read.py"
