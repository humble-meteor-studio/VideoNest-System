#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
[[ $# == 4 && ! -e $4 ]] || exit 2
ff=${1:A}
ref=${2:A}
candidate=${3:A}
result=${4:A}
tests=${0:A:h}
mkdir "$result"
scratch=$(mktemp -d /private/tmp/vn80-perf.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir -p tmp home profile Library
export HOME=$scratch/home CFFIXED_USER_HOME=$scratch/home TMPDIR=$scratch/tmp/ VIDEONEST_REGRESSION_DIR=$scratch/profile
{ echo '@testable import PlayerCore'; cat "$tests/PlayerBaseline.swift"; } > Probe.swift
for label in ref candidate; do
  dir=${(P)label}
  xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" -I "$dir" -L "$dir" -lPlayerCore Probe.swift -o "$label"
done
"$ff" -nostdin -loglevel error -n -f lavfi -i testsrc2=s=320x180:r=25:d=75 -c:v libx264 -preset ultrafast -threads 2 -g 25 -bf 0 main.mp4
for ext in mp4 mov; do
 "$ff" -nostdin -loglevel error -n -i main.mp4 -t 2 -c copy "short.$ext"
done
python3 - <<'PY'
from pathlib import Path
import shutil
for i in range(10000):
    ext=['mp4','mov'][i%2]
    p=Path('Library')/('Day%02d'%(i//1000))/('Set%02d'%((i//100)%10))/('Clip%05d.'%i+ext)
    p.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile("short."+ext,p)
PY
if [[ -n ${VN_BENCH_IDLE_AFTER:-} ]]; then
  for i in {1..120}; do
    [[ -e "$VN_BENCH_IDLE_AFTER" ]] && break
    sleep 3
  done
  [[ -e "$VN_BENCH_IDLE_AFTER" ]] || exit 3
fi
for trial in 1 2 3; do
 order=(ref candidate)
 if [[ $trial == 2 ]]; then order=(candidate ref); fi
 for label in $order; do
   mkdir -p "$scratch/$label-$trial"/{home,profile}
   export HOME=$scratch/$label-$trial/home CFFIXED_USER_HOME=$scratch/$label-$trial/home VIDEONEST_REGRESSION_DIR=$scratch/$label-$trial/profile
   for mode in cold warm; do
      count=0
      if [[ $mode == warm ]]; then count=6; fi
      ./"$label" "$scratch/Library" "$scratch/main.mp4" "$count" > "$result/$label-$trial-$mode.log"
   done
 done
done
