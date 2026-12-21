#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-stream.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer}.swift
       "$src/Camera/ExportDestination.swift" "$tests/NLEStream.swift")
shasum -a 256 "${files[@]}" "$tests/NLEStream.sh"
mkdir source
cp "${files[@]}" source/
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" source/*.swift -o check
for name in original reordered; do
    bf=0
    [[ "$name" == reordered ]] && bf=2
    "$ff" -nostdin -loglevel error -n -f lavfi -i "testsrc2=s=384x192:r=25:d=2" \
        -f lavfi -i sine=f=440:r=48000:d=2 -ac 2 -c:a pcm_s16le \
        -c:v libx264 -threads 2 -g 10 -bf "$bf" -sc_threshold 0 -crf 16 -pix_fmt yuv420p \
        -colorspace bt709 -color_trc bt709 -color_primaries bt709 "$name.mov"
done
shasum -a 256 *.mov > before.sha256
./check
shasum -a 256 -c before.sha256
python3 - "$ff" <<'PY'
import array, subprocess, sys
def decode(name, *args):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", name+".mov", *args, "-"])
def packets(name):
    raw=decode(name,"-map","0:v:0","-c","copy","-f","framehash","-hash","sha256")
    return [s.rsplit(b",",1)[1] for s in raw.splitlines() if not s.startswith(b"#")]
def sound(name):
    return decode(name,"-vn","-ac","2","-ar","48000","-f","s16le")
v=packets("original")
a=sound("original")
assert len(v)==50 and len(a)==96000*4
assert packets("all")==v and packets("cut")==v[10:40] and packets("mix")==v[10:40]
assert sound("all")==a and sound("cut")==a[19200*4:76800*4]
before=array.array("h",sound("cut"))
after=array.array("h",sound("mix"))
assert len(before)==len(after)==57600*2
assert max(abs(i*0.25-j) for i,j in zip(before,after)) <= 1
for name in ("all","cut","mix"):
    raw=decode(name,"-an","-fps_mode","passthrough","-pix_fmt","gray","-f","rawvideo")
    assert len(raw)==384*192*(50 if name=="all" else 30)
print("PASS packet SHA-256, full and trimmed video, PCM identity, sample-aligned quarter-gain remix")
PY
# Feasibility only. Re-encode the boundary groups of [13,37), retain the
# unchanged interior [20,30). These trial outputs never enter the editor.
for edge in 13 30; do
    "$ff" -nostdin -loglevel error -n -i original.mov -an \
        -vf "trim=start_frame=${edge}:end_frame=$((edge+7)),setpts=PTS-STARTPTS" \
        -c:v libx264 -threads 2 -g 7 -bf 0 -preset veryfast -pix_fmt yuv420p "$edge.mov"
done
"$ff" -nostdin -loglevel error -n -ss 0.8 -i original.mov -t 0.4 -an -c:v copy inner.mov
printf "file '13.mov'\\nfile 'inner.mov'\\nfile '30.mov'\\n" > groups.txt
"$ff" -nostdin -loglevel error -n -f concat -i groups.txt -c copy hybrid.mov
python3 - "$ff" <<'PY'
import re, subprocess, sys
def read(name, *args):
    return subprocess.check_output([sys.argv[1], "-nostdin", "-loglevel", "error", "-i", name+".mov", "-an", *args,"-"])
def headers(name):
    data = read(name,"-c:v","copy","-bsf:v","h264_mp4toannexb","-f","h264")
    return [b for b in re.split(b"\\x00\\x00(?:\\x00)?\\x01",data) if b and (b[0]&31) in (7,8)][:2]
def frames(name):
    data = read(name,"-fps_mode","passthrough","-pix_fmt","gray","-f","rawvideo")
    size=384*192
    return [data[i:i+size] for i in range(0,len(data),size)]
source=frames("original")
interior=frames("inner")
assert interior==source[20:30]
assert all(len(headers(name))==2 for name in ("13","inner","30"))
hybrid=frames("hybrid")
print("GOP trial only: frames",len(hybrid),"/24, middle decoded identically",hybrid[7:17]==interior,
      "uniform SPS/PPS",headers("13")==headers("inner")==headers("30"))
print("Boundary-only re-encoding remains unavailable in the app.")
PY
