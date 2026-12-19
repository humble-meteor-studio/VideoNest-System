#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -e "$2/libPlayerCore.dylib" && ! -e "$3" ]] || exit 2
ff=$1:A
core=$2:A
out=$3:A
tests=$0:A:h
mkdir "$out"
cd "$out"
mkdir home tmp profile copies
export HOME=$out/home TMPDIR=$out/tmp/ CFFIXED_USER_HOME=$out/home VIDEONEST_REGRESSION_DIR=$out/profile NSUnbufferedIO=YES
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$core/modules" \
   -I "$core" -L "$core" -lPlayerCore "$tests/Creative81.swift" -o check
function generate { "$ff" -nostdin -loglevel error -n "$@"; }
function scene {
    local name=$1 color=$2 pitch=$3
    shift 3
    generate -f lavfi -i "color=${color}:s=320x180:r=25:d=2" -f lavfi -i "sine=f=${pitch}:r=48000:d=2" -t 2 -ac 2 -threads 2 "$@" "$name"
}
scene A.mkv red 400 -c:v libx264 -preset ultrafast -c:a aac
scene B.avi blue 500 -c:v mjpeg -q:v 3 -c:a pcm_s16le
scene C.webm yellow 600 -c:v libvpx-vp9 -deadline realtime -cpu-used 5 -c:a libopus
scene D.asf magenta 700 -c:v mjpeg -q:v 3 -c:a pcm_s16le
generate -f lavfi -i sine=f=100:r=48000:d=10 -ac 2 -c:a pcm_s16le music.wav
printf '1\n00:00:00,000 --> 00:00:01,000\nHello\n' > text.srt
generate -i A.mkv -i text.srt -map 0 -map 1 -c copy Bad.mkv
cp A.mkv fake.avi
shasum -a256 *.mkv *.avi *.webm *.asf *.wav > originals
./check
shasum -a256 -c originals
generate -i Travel.mov -map 0:v:0 -fps_mode passthrough -pix_fmt rgb24 -vf 'scale=32:18' -f rawvideo frames.rgb -map 0:a:0 -ar 48000 -ac 1 -f s16le sound.pcm
python3 - <<'PY'
from pathlib import Path
from array import array
import math
raw=Path('frames.rgb').read_bytes()
sound=array('h',Path('sound.pcm').read_bytes())
assert len(raw)==200*32*18*3 and len(sound)==8*48000
preview=Path("preview.rgb").read_bytes()
assert len(preview)==12
for t,rgb in enumerate([(255,0,0),(0,0,255),(255,255,0),(255,0,255)]):
 start=(25+t*50)*32*18*3+3*(32*2+2)
 pixel=raw[start:start+3]
 expected=preview[t*3:t*3+3]
 print('Rec.709 preview vs movie', t, list(expected),list(pixel))
 assert len(pixel)==3 and all((v>180 if ref else v<80) for ref,v in zip(rgb,pixel)),(t,list(pixel))
 for frame in range(50*t,50*t+50):
  offset=(frame*32*18+32*2+2)*3
  sample=raw[offset:offset+3]
  assert max(abs(a-b) for a,b in zip(expected,sample))<16,(frame,list(sample),list(expected))
 data=sound[(1+2*t)*48000: (1+2*t)*48000+4800]
 def strength(hz):
  return abs(sum(v*complex(math.cos(i*math.tau*hz/48000),math.sin(i*math.tau*hz/48000)) for i,v in enumerate(data)))/len(data)
 assert strength(400+t*100)>150 and strength(100)>8,(t,strength(400+t*100),strength(100))
print('PASS independent output readback, all 200 frames in order, source tones plus music, synchronized lengths')
PY
