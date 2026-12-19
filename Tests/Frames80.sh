#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 3 && -x "$1" && -f "$2/libPlayerCore.dylib" && -f "$3/libPlayerCore.dylib" ]] || exit 2
tests=${0:A:h}
ff=${1:A}
ref=${2:A}
new=${3:A}
scratch=$(mktemp -d /private/tmp/vn-frames80.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir modules
shasum -a 256 "$ref/libPlayerCore.dylib" "$new/libPlayerCore.dylib" "$tests"/Frames80.{sh,swift}
for version in ref new; do
    core=${(P)version}
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
      -I "$core" -L "$core" -lPlayerCore "$tests/Frames80.swift" -o "$version"
done
# Binary source-frame IDs in top row; motion and detail below. Same 60
# synthetic frames, silent stereo audio, 25 fps, x1. Analyse IDs 5 through 54.
input=(-nostdin -loglevel error -n -f lavfi -i "testsrc2=s=896x504:r=25:d=2.4,geq=lum='if(lt(Y,32),16+219*gt(bitand(N,pow(2,floor(X/128))),0),lum(X,Y))':cb='if(lt(Y,16),128,cb(X,Y))':cr='if(lt(Y,16),128,cr(X,Y))'" -f lavfi -i anullsrc=r=48000:cl=stereo:d=2.4)
"$ff" "${input[@]}" -c:v libx264 -preset veryfast -threads 2 -g 25 -bf 2 -c:a pcm_s16le h264.mov
"$ff" "${input[@]}" -c:v libx265 -preset veryfast -pix_fmt yuv420p -x265-params 'log-level=error:keyint=25:min-keyint=25:scenecut=0:open-gop=0:bframes=3:pools=2' -c:a aac -ac 2 hevc.mkv
shasum -a 256 h264.mov hevc.mkv | tee originals
for round in 1 2 3; do
    order=(ref new)
    if ((round == 2)); then order=(new ref); fi
    for version in $order; do
        tag=$version-$round
        mkdir -p "$tag"/{home,tmp,session}
        export HOME="$scratch/$tag/home" CFFIXED_USER_HOME="$scratch/$tag/home" TMPDIR="$scratch/$tag/tmp/" VIDEONEST_REGRESSION_DIR="$scratch/$tag/session" NSUnbufferedIO=YES
        "./$version" "$tag" | tee -a readings
    done
done
shasum -a 256 -c originals
python3 - <<'PY'
from statistics import median
values = {}
for row in open('readings'):
    if not row.startswith('RESULT '): continue
    _,tag,media,expected,received,missing,duplicates,reversed_,opening = row.split()
    build,index = tag.split('-')
    values.setdefault(('M07',media,build),[]).append(int(missing))
    if opening!='-': values.setdefault(('M02',media,build),[]).append(float(opening))
assert len(values)==6 and all(len(v)==3 for v in values.values())
for key,nums in sorted(values.items()):
    print(*key, 'samples', nums, 'median',median(nums),'spread',round(max(nums)-min(nums),3))
    if key[-1]=='new':
        ref=values[key[:-1]+('ref',)]
        print('paired differences', [round(a-b,3) for a,b in zip(nums,ref)])
        if median(ref)>0: print('median change percent',round(100*(median(nums)/median(ref)-1),2))
PY
