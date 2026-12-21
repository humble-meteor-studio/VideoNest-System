#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d /private/tmp/vn-layers.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
files=("$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,Variants,AudioMixer,Picture,Playback,ExportJob,Writer,Document,RevisionFile}.swift
       "$src/Camera/ExportDestination.swift" "$tests/NLELayers.swift")
shasum -a 256 "${files[@]}" "$tests/NLELayers.sh"
xcrun swiftc -O -swift-version 6 -D NLE_PICTURE_TEST -target arm64-apple-macosx27.0 \
    -module-cache-path "$scratch/modules" "${files[@]}" -o check
function generate_media {
    "$ff" -nostdin -loglevel error -n "$@"
}
generate_media -f lavfi -i sine=f=880:r=48000:d=3 -ac 2 -c:a pcm_s16le music.wav
generate_media -f lavfi -i "color=red@0.5:s=640x360,format=rgba" -frames:v 1 -threads 1 overlay.png
generate_media -f lavfi -i "color=blue:s=640x360:r=25:d=2" -f lavfi -i sine=f=440:r=48000:d=2 \
    -ac 2 -c:a pcm_s16le -c:v libx264 -threads 2 -pix_fmt yuv420p -g 25 \
    -colorspace bt709 -color_trc bt709 -color_primaries bt709 blue.mov
generate_media -f lavfi -i "nullsrc=s=640x360:r=25:d=1,format=yuv420p10le,geq=lum='if(lt(X,W/2),240,600)':cb=512:cr=512" \
    -c:v libx265 -preset ultrafast -x265-params 'pools=1:frame-threads=1:log-level=error:colorprim=9:transfer=16:colormatrix=9' -tag:v hvc1 \
    -color_primaries bt2020 -colorspace bt2020nc -color_trc smpte2084 -pix_fmt yuv420p10le landscape.mp4
generate_media -display_rotation:v:0 90 -i landscape.mp4 -c copy portrait.mp4
shasum -a 256 *.mov *.mp4 *.wav *.png > before.sha256
./check reference
"$ff" -nostdin -hide_banner -i output.mov -f null - 2>&1 | grep 'Video: h264' | grep 'bt709'
"$ff" -nostdin -loglevel error -i output.mov -vn -ac 1 -ar 48000 -f f32le sound.raw
python3 - <<'PY'
import array, math
with open("sound.raw", "rb") as stream:
    data = array.array("f", stream.read())
assert len(data) == 48000
def amplitude(f):
    return sum(v*math.sin(2*math.pi*f*i/48000) for i, v in enumerate(data))/24000
assert amplitude(440) > 0.07 and amplitude(880) > 0.07
print("PASS second-clip export, 48,000 samples and both tones")
PY
for width in 1920 3840; do
    height=$((width*9/16))
    filter="drawbox=x=0:y=0:w=iw:h=ih/8:c=black:t=fill"
    for i in {0..7}; do
        filter+=",drawbox=x=iw*$i/8:y=0:w=iw/8:h=ih/8:c=white:t=fill:enable='gt(bitand(n+1,$((1<<i))),0)'"
    done
    generate_media -f lavfi -i "testsrc2=s=${width}x${height}:r=25:d=3" \
        -f lavfi -i sine=f=440:r=48000:d=3 -vf "$filter" -ac 2 -c:a pcm_s16le \
        -c:v libx264 -threads 3 -preset ultrafast -g 25 -bf 2 -crf 20 -pix_fmt yuv420p "$width.mov"
    generate_media -i "$width.mov" -an -vf scale=640:360 -c:v libx264 \
        -threads 2 -g 25 -crf 17 -pix_fmt yuv420p "$width-proxy.mov"
    shasum -a 256 "$width.mov" "$width-proxy.mov" >> before.sha256
    ./check "$width" original
    ./check "$width" proxy
done
shasum -a 256 -c before.sha256
