#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=/path/to/core zsh Tests/Rates71.sh /path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && -n "$2" && ! -e "$2" && ! -L "$2" && -d "${VN_ENTRY_CORE:-}" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
core=${VN_ENTRY_CORE:A}
mkdir "$out"
scratch=$(mktemp -d /private/tmp/vn71-rates.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
shasum -a 256 "$core/libPlayerCore.dylib" > "$out/module.sha256"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    -I "$core" -L "$core" -lPlayerCore "$tests/Rates71.swift" -o check
function renderFixture() {
    local label=$1 size=$2 rate=$3 duration=$4
    local -a video
    if [[ "$size" == 320x180 ]]; then
        video=(-c:v libx264 -preset ultrafast -threads 2 -g 24 -bf 0)
    else
        video=(-c:v prores_ks -profile:v 0 -threads 2 -pix_fmt yuv422p10le)
    fi
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=${size}:r=${rate}:d=${duration}" \
        -f lavfi -i "sine=f=440:r=48000:d=$duration" "${video[@]}" -c:a pcm_s16le \
        -video_track_timescale 120000 -movie_timescale 120000 "$label.mov"
}
renderFixture 48 320x180 48 1
renderFixture 100 320x180 100 1
renderFixture 119 320x180 120000/1001 1.001
renderFixture 5K 5120x2880 25 2
renderFixture 8K 7680x4320 25 2
shasum -a 256 *.mov > "$out/originals.sha256"
./check | tee "$out/results.log"
python3 - "$ff" <<'PY' |tee -a "$out/results.log"
import array, math, subprocess, sys
for name, samples in [('48',48000),('100',48000),('119',48048),('5K',96000),('8K',96000)]:
    def sound(path):
        return array.array('f',subprocess.check_output([sys.argv[1],'-v','error','-i',path,'-map','0:a:0','-ac','1','-ar','48000','-f','f32le','-']))
    a,b = sound(name+'.mov'), sound(name+'-render.mov')
    assert len(a)==len(b)==samples, (name,len(a),len(b))
    correlation = sum(x*y for x,y in zip(a,b))/math.sqrt(sum(x*x for x in a)*sum(y*y for y in b))
    assert correlation > .999, (name,correlation)
    print("PASS",name,"independent PCM check",len(b),"samples, correlation",round(correlation,5))
PY
shasum -c "$out/originals.sha256"
