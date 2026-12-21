#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || exit 2
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-variants.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir -p home tmp first/media
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/" NSUnbufferedIO=YES
enc=(-c:v libx264 -threads 2 -g 25 -bf 0 -colorspace bt709 -color_primaries bt709 -color_trc bt709)
film=first/media/film.mov
"$ff" -nostdin -loglevel error -n -f lavfi \
    -i "color=red:s=384x192:r=25:d=1[r];color=green:s=384x192:r=25:d=1[g];color=blue:s=384x192:r=25:d=1[b];[r][g][b]concat=n=3:v=1:a=0" \
    -vf "scale=in_color_matrix=bt601:out_color_matrix=bt709" "$enc[@]" "$film"
"$ff" -nostdin -loglevel error -n -i "$film" -vf "select='lt(n,25)+gte(n,50)',settb=1/25,setpts=N" -r 25 -fps_mode cfr "$enc[@]" first/repair.mov
"$ff" -nostdin -loglevel error -n -i "$film" -vf scale=192:96 "$enc[@]" first/proxy.mov
"$ff" -nostdin -loglevel error -n -i "$film" -c copy first/temporary.mov
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer,Variants}.swift "$src"/Camera/ExportDestination.swift \
    "$tests/NLEVariantChecks.swift" -o check
./check
python3 - "$ff" <<'PY'
import subprocess, sys
for file in ("final.mov", "restored.mov"):
    frames = subprocess.check_output([sys.argv[1], "-nostdin","-loglevel","error","-i",file,
                                      "-pix_fmt","rgb24","-f","rawvideo","-"])
    size=384*192*3
    assert len(frames)==25*size
    for i in range(25):
        image=frames[i*size:(i+1)*size]
        assert image[2]>200 and image[0]<32, (file,i,image[:3])
        assert (max(image[150*384*3+1::3])>128)==(i<5), (file,i,max(image[150*384*3+1::3]))
print("PASS both decoded outputs show blue after the gap and title on frames 0 through 4")
PY
