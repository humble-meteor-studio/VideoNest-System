#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ $# == 1 && -x "$1" ]] || { echo "Pass a developer FFmpeg with libx264."; exit 2; }
tests=${0:A:h}
src=$tests/../Sources/VideoNest
ff=${1:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-edit-proof.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
for name in variable fixed25 fixed60; do
    rate=60
    select=()
    case "$name" in
      variable) freq=330; select=(-vf "select='lt(mod(n,4),2)'" -fps_mode vfr) ;;
      fixed25) freq=550; rate=25 ;;
      fixed60) freq=880 ;;
    esac
    "$ff" -nostdin -loglevel error -n -f lavfi \
      -i "nullsrc=s=384x192:r=${rate}:d=4,geq=lum='16+219*gt(bitand(N+1,pow(2,floor(X/32))),0)':cb=128:cr=128" \
      -f lavfi -i "sine=f=${freq}:r=48000:d=4" $select -c:v libx264 -threads 2 -g "$rate" -pix_fmt yuv420p -bf 2 \
      -ac 2 -c:a pcm_s16le "$name.mov"
done
shasum -a 256 *.mov > originals
xcrun swiftc -O -swift-version 6 -target arm64-apple-macosx27.0 \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,Operations,AudioMixer,Picture,ExportJob,Writer}.swift "$src/Camera/ExportDestination.swift" "$tests/NLEProof.swift" -o check
./check
shasum -a 256 -c originals
python3 "$tests/NLEProof.py" "$ff"
