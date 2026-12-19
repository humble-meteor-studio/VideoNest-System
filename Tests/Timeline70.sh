#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# VN_ENTRY_CORE=/path/to/core zsh Tests/Timeline70.sh /path/to/ffmpeg NEW_REPORT_DIR
set -euo pipefail
umask 077
[[ $# == 2 && -x "$1" && ! -e "$2" && -d "$VN_ENTRY_CORE" ]] || exit 2
tests=${0:A:h}
out=${2:A}
ff=${1:A}
core=${VN_ENTRY_CORE:A}
mkdir -p "$out"
scratch=$(mktemp -d /private/tmp/vn-assembly.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp profile modules
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" -I "$core" -L "$core" -lPlayerCore "$tests/Timeline70.swift" -o check
"$ff" -nostdin -loglevel error -n -f lavfi -i color=red:s=320x180:r=25:d=2 -f lavfi -i sine=f=220:d=2:r=48000 -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 -c:a pcm_s16le A.mov
"$ff" -nostdin -loglevel error -n -f lavfi -i color=blue:s=320x180:r=25:d=1 -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 B.mov
"$ff" -nostdin -loglevel error -n -i A.mov -vn -acodec pcm_s16le tone.wav
shasum -a 256 A.mov B.mov tone.wav > "$out/originals.sha256"
./check | tee "$out/results.log"
"$ff" -nostdin -loglevel error -i Program.mov -vf scale=1:1 -pix_fmt rgb24 -f rawvideo color.rgb
for v in A Program; do "$ff" -nostdin -loglevel error -i "$v.mov" -map 0:a -ac 1 -ar 48000 -f s16le "$v.pcm"; done
python3 - <<'PY' | tee -a "$out/results.log"
from pathlib import Path
from array import array
data=Path("color.rgb").read_bytes()
assert len(data)==50*3
assert [r>b for r,b in zip(data[::3],data[2::3])]==[True]*15+[False]*15+[True]*20
a,b=[array('h',Path(f+'.pcm').read_bytes()) for f in ('A','Program')]
assert len(a)==len(b)==96_000
assert max(abs(i-j) for i,j in zip(a,b))<=2
print("PASS decoded 50 frames at exact switches and 96,000 master audio samples")
PY
shasum -a 256 -c "$out/originals.sha256"
