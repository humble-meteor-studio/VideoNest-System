#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=/path/to/core zsh Tests/Studio70.sh /path/to/ffmpeg new-report-directory
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" && -d "$VN_ENTRY_CORE" ]] || exit 2
out=${2:A}
ff=${1:A}
core=${VN_ENTRY_CORE:A}
tests=${0:A:h}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn70-regression.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
for test in Delivery70 Studio70 Audio70; do
    xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" -I "$core" -L "$core" -lPlayerCore "$tests/$test.swift" -o "$test"
done
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=480x270:r=25:d=1 -f lavfi -i sine=f=320:d=1:r=48000 -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le source.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=1024x128:r=25:d=0.4,format=yuv422p10le,geq=lum='64+X*875/1023':cb=512:cr=512" -color_primaries bt709 -color_trc bt709 -colorspace bt709 -c:v prores_ks -profile:v 3 -threads 2 gradient.mov
shasum -a 256 gradient.mov source.mov > originals.sha256
./Delivery70 |tee "$out/exports.log"
./Delivery70 --ten |tee -a "$out/exports.log"
python3 - "$ff" <<'PY' |tee -a "$out/exports.log"
import array, subprocess, sys
for ver in ("", "-ten"):
    for codec, pattern in [("hevc", "hevc (Main 10)" if ver else "hevc (Main)"),("proRes","apcn"),("proResHQ","apch")]:
        p = subprocess.run([sys.argv[1], "-nostdin","-i", codec+ver+".mov", "-map","0:v:0","-pix_fmt","yuv422p10le","-f","rawvideo","-"], capture_output=True, check=True)
        description = p.stderr.decode().split("Output #")[0]
        assert pattern in description, description
        if codec != "hevc": assert "yuv422p10le" in description
        if not ver:
            assert "pcm_f32le" in description and len(p.stdout)==25*480*270*4
            print("PASS", pattern, "25 frames, PCM")
        else:
            assert len(p.stdout)==10*1024*128*4
            levels = array.array('H',p.stdout[:2048])
            unique = len(set(levels))
            assert unique > 300 and levels[-1] > levels[0]+700, (pattern,unique)
            print("PASS 10-bit ramp", pattern, unique, "distinct luma values")
PY
./Studio70 | tee "$out/studio.log"
cp *.png "$out/"
./Audio70 | tee "$out/audio.log"
shasum -c originals.sha256
