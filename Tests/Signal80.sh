#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && -e "$2/libPlayerCore.dylib" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
core=${2:A}
scratch=$(mktemp -d /private/tmp/vn-signal80.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
    -I "$core" -L "$core" -lPlayerCore "$tests/Signal80.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=1024x256:r=25:d=0.48,format=yuv422p10le,geq=lum='64+876*X/(W-1)':cb='512':cr='512'" \
    -f lavfi -i 'aevalsrc=0.125|-0.0625:s=48000:d=0.48' -c:v prores_ks -profile:v 2 -threads 2 -pix_fmt yuv422p10le \
    -colorspace bt709 -color_trc bt709 -color_primaries bt709 -movflags +write_colr -c:a pcm_s16le gradient.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i 'testsrc2=s=1024x256:r=25:d=0.48' \
    -c:v prores_ks -profile:v 2 -threads 2 -pix_fmt yuv422p10le -colorspace bt709 -color_trc bt709 -color_primaries bt709 bars.mov
shasum -a 256 gradient.mov bars.mov > originals
./check
[[ -f complete ]]
shasum -a 256 -c originals
for movie in gradient before after; do
    "$ff" -hide_banner -nostdin -n -i "$movie.mov" -frames:v 1 -pix_fmt yuv422p10le -f rawvideo "$movie.yuv" \
        -vn -acodec pcm_f32le -f f32le "$movie.pcm" 2>"$movie.log"
    if [[ $movie != gradient ]]; then
        grep -q 'apcn .*yuv422p10le(bt709, progressive), 1024x256.*25 fps' "$movie.log"
        grep -q 'pcm_f32le .*48000 Hz, stereo' "$movie.log"
    fi
    grep -m 2 'Stream #0:[01].*\(Video:\|Audio:\)' "$movie.log"
done
python3 - <<'PY'
import array
from pathlib import Path
for name in ['gradient', 'before', 'after']:
    data = array.array('H', Path(name+'.yuv').read_bytes())
    line = data[128 * 1024:129 * 1024]
    samples = array.array('f', Path(name+'.pcm').read_bytes())
    print(name, 'luma levels',len(set(line)), 'range',min(line),max(line), 'audio frames', len(samples)//2,'stereo at 250 ms',list(samples[24000:24002]))
    assert len(samples)==46080
    assert len(set(line)) > 256 and min(line)<100 and max(line)>900
    expected = 0.0625 if name == 'after' else 0.125
    assert abs(samples[24000]-expected) < 1e-5 and abs(samples[24001]+expected/2) < 1e-5
print("PASS independent 10-bit and PCM decoding")
PY
