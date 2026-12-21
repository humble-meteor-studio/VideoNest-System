#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-grade.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer,Portable,Document,RevisionFile}.swift
       "$src/Camera/ExportDestination.swift" "$tests/NLEGrade.swift")
shasum -a 256 "${files[@]}" "$tests/NLEGrade.sh"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i "color=0x505050:s=384x192:r=25:d=2" \
    -c:v libx264 -threads 2 -crf 12 -color_primaries bt709 -colorspace bt709 -color_trc bt709 gray.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i "nullsrc=s=384x192:r=25:d=1,format=yuv420p10le,geq=lum=380:cb=512:cr=512" \
    -c:v libx265 -preset ultrafast -x265-params 'pools=1:frame-threads=1:log-level=error:colorprim=9:transfer=16:colormatrix=9' \
    -tag:v hvc1 -color_primaries bt2020 -colorspace bt2020nc -color_trc smpte2084 -pix_fmt yuv420p10le hdr.mp4
"$ff" -nostdin -loglevel error -n -f lavfi \
    -i "nullsrc=s=384x192:r=60:d=2,geq=lum='16+219*gt(bitand(N+1,pow(2,floor(X/32))),0)':cb=128:cr=128" \
    -f lavfi -i "sine=f=440:r=48000:d=2" -vf "select='lt(mod(n,4),2)'" -fps_mode vfr \
    -c:v libx264 -threads 2 -g 24 -pix_fmt yuv420p -bf 2 -ac 2 -c:a pcm_s16le vfr.mov
shasum -a 256 *.mov *.mp4 > before.sha256
./check
shasum -a 256 -c before.sha256
python3 - "$ff" <<'PY'
import array, subprocess, sys
def decode(name, *args):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", name+".mov", *args, "-"])
for mode in ("normal", "ramp", "reverse"):
    data = decode(mode, "-an", "-fps_mode", "passthrough", "-pix_fmt", "gray", "-f", "rawvideo")
    assert len(data) == 40*384*192
    for i in range(40):
        frame = data[i*384*192:(i+1)*384*192]
        bits = sum((frame[12*384+16+j*32] > 128) << j for j in range(12))
        # Source runs 60 fps, with only samples 0 and 1 of every four retained.
        # Ramp u=(t+t^2)/2. Reverse starts one tick before the source out-point.
        tick = i*1411200
        if mode == "reverse": tick = 56448000-1-tick
        if mode == "ramp": tick = 17640*i*(40+i)
        n = tick // 588000
        target = n - max(0, n % 4 - 1) + 1
        assert bits == target, (mode,i,bits,target)
        # Rightmost stripes are always black. A centered title crosses that area.
        area = [frame[y*384+x] for y in range(143,181) for x in range(173,211)]
        if 15 <= i < 25: assert max(area) > 160, (mode,i,"missing title")
    if mode != "reverse":
        sound = array.array("f", decode(mode,"-vn","-ac","1","-ar","48000","-f","f32le"))
        assert len(sound) == 76800 and max(sound) > 0.05, (mode,len(sound))
    print("PASS",mode,"40 independently decoded VFR IDs and title")
PY
